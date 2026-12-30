// CharOfLead matchmaker — Cloudflare Worker + Durable Object (free tier, control plane only).
// Issues guest/reconnect tokens compatible with server/relay_server.js, allocates the
// least-loaded dedicated ENet shard, queues when dedicated-only capacity is full,
// falls back to a 2P relay room, and returns signed connection tickets.
// Game traffic NEVER passes through Cloudflare: clients connect directly to shard_ip:shard_port (UDP/ENet).

const SHARD_TTL_MS = 45000;
const SEAT_TTL_MS = 30000;
const TICKET_TTL_S = 120;
const RECONNECT_TTL_S = 900;
const QUEUE_ALARM_MS = 4000;
const MAX_SHARDS = 64;
const MAX_QUEUE = 512;

function requireSecret(env) {
    const secret = String((env && env.MATCH_SECRET) || '').trim();
    if (!secret) throw new Error('MATCH_SECRET not configured (fail-closed)');
    return secret;
}
function randomHex(byteCount) {
    const bytes = new Uint8Array(byteCount);
    crypto.getRandomValues(bytes);
    let out = '';
    for (const b of bytes) out += b.toString(16).padStart(2, '0');
    return out;
}
function randomRoomCode() {
    return String(100000 + crypto.getRandomValues(new Uint32Array(1))[0] % 900000);
}
function b64urlEncode(text) {
    const bytes = new TextEncoder().encode(text);
    let bin = '';
    for (const b of bytes) bin += String.fromCharCode(b);
    return btoa(bin).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}
function b64urlDecode(text) {
    const pad = (4 - (text.length % 4)) % 4;
    const bin = atob(text.replace(/-/g, '+').replace(/_/g, '/') + '='.repeat(pad));
    const bytes = Uint8Array.from(bin, c => c.charCodeAt(0));
    return new TextDecoder().decode(bytes);
}
async function hmacHex(payload, secret) {
    const key = await crypto.subtle.importKey('raw', new TextEncoder().encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
    const sig = await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(payload));
    return Array.from(new Uint8Array(sig), b => b.toString(16).padStart(2, '0')).join('');
}
function safeEqual(a, b) {
    const x = new TextEncoder().encode(String(a || ''));
    const y = new TextEncoder().encode(String(b || ''));
    if (x.length !== y.length) return false;
    let diff = 0;
    for (let i = 0; i < x.length; i++) diff |= x[i] ^ y[i];
    return diff === 0;
}
async function issueGuest(env) {
    const secret = requireSecret(env);
    const ttl = Math.max(30, Math.min(86400, Number(env.TOKEN_TTL || 600)));
    const sub = 'guest-' + randomHex(12);
    const exp = Math.floor(Date.now() / 1000) + ttl;
    const sig = await hmacHex(`${sub}:${exp}:${ttl}`, secret);
    const token = b64urlEncode(JSON.stringify({ sub, exp, ttl, sig }));
    return { token, sub, exp, ttl };
}
async function verifySignedToken(token, env, prefix) {
    if (!token || typeof token !== 'string' || token.length > 1024) return null;
    try {
        const p = JSON.parse(b64urlDecode(token));
        if (!p || typeof p.sub !== 'string' || !p.sub.startsWith(prefix)) return null;
        if (!/^[0-9a-f]{24}$/.test(p.sub.slice(prefix.length))) return null;
        const exp = Number(p.exp), ttl = Number(p.ttl);
        if (!Number.isFinite(exp) || !Number.isFinite(ttl) || exp < Math.floor(Date.now() / 1000)) return null;
        const expected = await hmacHex(`${p.sub}:${exp}:${ttl}`, requireSecret(env));
        return safeEqual(expected, p.sig) ? p : null;
    } catch (_) {
        return null;
    }
}
async function issueReconnect(env) {
    const secret = requireSecret(env);
    const ttl = RECONNECT_TTL_S;
    const sub = 'reconnect-' + randomHex(12);
    const exp = Math.floor(Date.now() / 1000) + ttl;
    const sig = await hmacHex(`${sub}:${exp}:${ttl}`, secret);
    return {
        token: b64urlEncode(JSON.stringify({ sub, exp, ttl, sig })),
        sub, exp, ttl,
    };
}
// Matches relay_server.js signTicket() so tickets verify on either control plane.
function ticketSigningBody(ticket) {
    return [
        ticket.room,
        String(ticket.shard_ip ?? ''),
        Number(ticket.shard_port),
        ticket.token,
        Number(ticket.ttl),
        Number(ticket.exp),
    ].join(':');
}
async function signTicket(ticket, env) {
    return hmacHex(ticketSigningBody(ticket), requireSecret(env));
}
function corsHeaders(env, req) {
    const origin = String(req.headers.get('Origin') || '');
    const allowList = String((env && env.ALLOWED_ORIGINS) || 'https://perchance.org')
        .split(',').map(s => s.trim()).filter(Boolean);
    let allow = allowList[0] || 'https://perchance.org';
    for (const pattern of allowList) {
        if (pattern === '*') continue;
        if (pattern === origin) { allow = origin; break; }
        if (pattern.includes('*')) {
            const re = new RegExp('^' + pattern.replace(/[.+?^${}()|[\]\\]/g, '\\$&').replace(/\*/g, '[a-z0-9.-]+') + '$', 'i');
            if (re.test(origin)) { allow = origin; break; }
        }
    }
    return {
        'Access-Control-Allow-Origin': allow,
        'Vary': 'Origin',
        'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
        'Access-Control-Allow-Headers': 'Content-Type, Authorization',
        'Content-Type': 'application/json; charset=utf-8',
        'Cache-Control': 'no-store',
        'X-Content-Type-Options': 'nosniff',
    };
}
function reply(status, obj, env, req) {
    return new Response(JSON.stringify(obj), { status, headers: corsHeaders(env, req) });
}

export default {
    async fetch(req, env) {
        try {
            if (!env || !env.MATCH_SECRET) {
                return reply(503, { ok: false, error: 'MATCH_SECRET not configured (fail-closed)' }, env || {}, req);
            }
            if (!env.MATCHMAKER) {
                return reply(503, { ok: false, error: 'MATCHMAKER Durable Object binding missing' }, env, req);
            }
            const id = env.MATCHMAKER.idFromName('global');
            return await env.MATCHMAKER.get(id).fetch(req);
        } catch (e) {
            return reply(500, { ok: false, error: String(e) }, env || {}, req);
        }
    },
};

export class MatchmakerDO {
    constructor(state, env) {
        this.state = state;
        this.env = env;
    }

    async fetch(req) {
        const env = this.env;
        if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: corsHeaders(env, req) });
        if (!env || !env.MATCH_SECRET) {
            return reply(503, { ok: false, error: 'MATCH_SECRET not configured (fail-closed)' }, env || {}, req);
        }
        const url = new URL(req.url);
        const path = url.pathname;
        const now = Date.now();

        if (path === '/health' && req.method === 'GET') return reply(200, { ok: true, service: 'matchmaker' }, env, req);
        if (path === '/auth/guest' && req.method === 'GET') {
            const guest = await issueGuest(env);
            return reply(200, { ok: true, token: guest.token, exp: guest.exp, ttl: guest.ttl }, env, req);
        }
        if (path === '/shard/heartbeat' && req.method === 'POST') {
            const key = String(req.headers.get('Authorization') || '').replace(/^Bearer /i, '')
                || String(req.headers.get('X-Shard-Key') || '');
            const expected = env.SHARD_SECRET || env.MATCH_SECRET;
            if (!safeEqual(key, expected)) return reply(401, { ok: false, error: 'unauthorized shard' }, env, req);
            const body = await req.json().catch(() => ({}));
            if (!body || typeof body !== 'object') return reply(400, { ok: false, error: 'invalid JSON' }, env, req);
            const id = String(body.id || '').trim();
            const ip = String(body.ip || '').trim();
            if (!id || !ip) return reply(400, { ok: false, error: 'id and ip required' }, env, req);
            const entry = {
                id, ip,
                port: Math.max(1, Math.min(65535, Number(body.port || 7777))),
                capacity: Math.max(2, Math.min(32, Number(body.capacity || 32))),
                players: Math.max(0, Math.min(32, Number(body.players || 0))),
                region: String(body.region || env.REGION || ''),
                lastSeen: now,
            };
            if (entry.players > entry.capacity) entry.players = entry.capacity;
            const shards = this._liveShards(await this.state.storage.get('shards'));
            const idx = shards.findIndex(s => s.id === entry.id);
            if (idx >= 0) shards[idx] = entry;
            else if (shards.length < MAX_SHARDS) shards.push(entry);
            await this.state.storage.put('shards', shards);
            return reply(200, { ok: true, shards: shards.length }, env, req);
        }

        const authToken = String(req.headers.get('Authorization')?.replace(/^Bearer /i, '')
            || url.searchParams.get('token') || '');
        const guest = await verifySignedToken(authToken, env, 'guest-');
        if (!guest) return reply(401, { ok: false, error: 'auth required (GET /auth/guest)' }, env, req);
        const sub = guest.sub;

        if (path === '/match' && req.method === 'POST') {
            const body = await req.json().catch(() => ({}));
            // Reclaim an existing seat with a signed reconnect token (valid 15 min).
            if (body && body.reconnect_token) {
                const rec = await verifySignedToken(body.reconnect_token, env, 'reconnect-');
                if (rec) {
                    const saved = await this.state.storage.get('reconnect:' + rec.sub);
                    if (saved && saved.exp > now && saved.ticket && saved.ticket.exp > Math.floor(now / 1000)) {
                        await this.state.storage.put('seat:' + sub, { ticket: saved.ticket, exp: now + SEAT_TTL_MS });
                        return reply(200, { ok: true, matched: true, reconnected: true, ...saved.ticket }, env, req);
                    }
                }
            }
            // Idempotent retry by the same guest returns their live seat.
            const existingSeat = await this.state.storage.get('seat:' + sub);
            if (existingSeat && existingSeat.ticket && existingSeat.ticket.exp > Math.floor(now / 1000)) {
                return reply(200, { ok: true, matched: true, ...existingSeat.ticket }, env, req);
            }
            return reply(200, await this._assign(sub, body || {}), env, req);
        }
        if (path === '/match/status' && req.method === 'GET') {
            const seat = await this.state.storage.get('seat:' + sub);
            if (seat && seat.exp > now && seat.ticket && seat.ticket.exp > Math.floor(now / 1000)) {
                return reply(200, { ok: true, matched: true, ...seat.ticket }, env, req);
            }
            const queue = await this.state.storage.get('queue') || [];
            const pos = queue.findIndex(q => q.sub === sub);
            return reply(200, { ok: true, matched: false, queued: pos >= 0, queue_position: pos + 1 }, env, req);
        }
        if (path === '/match/cancel' && req.method === 'POST') {
            const queue = await this.state.storage.get('queue') || [];
            await this.state.storage.put('queue', queue.filter(q => q.sub !== sub));
            await this.state.storage.delete('seat:' + sub);
            return reply(200, { ok: true }, env, req);
        }
        if (path === '/lobby' && req.method === 'GET') {
            const shards = this._liveShards(await this.state.storage.get('shards'));
            const queue = await this.state.storage.get('queue') || [];
            return reply(200, {
                ok: true,
                shards: shards.length,
                capacity: shards.reduce((a, s) => a + s.capacity, 0),
                players: shards.reduce((a, s) => a + s.players, 0),
                waiting: queue.length,
                max_players_per_shard: 32,
            }, env, req);
        }
        return reply(404, { ok: false, error: 'not found' }, env, req);
    }

    async alarm() {
        await this._flushQueue();
    }

    _liveShards(shards) {
        const now = Date.now();
        return (Array.isArray(shards) ? shards : []).filter(s => s && s.id && now - Number(s.lastSeen || 0) < SHARD_TTL_MS);
    }

    _openShards(shards) {
        return shards.filter(s => Number(s.players) < Number(s.capacity))
            .sort((a, b) => (Number(a.players) - Number(b.players)) || (String(a.id).localeCompare(String(b.id))));
    }

    async _makeTicket(sub, mode, shard, body = {}) {
        const env = this.env;
        const now = Date.now();
        const reconnect = await issueReconnect(env);
        const ticket = {
            mode,
            room: randomRoomCode(),
            shard_ip: shard ? shard.ip : null,
            shard_port: shard ? shard.port : 0,
            capacity: shard ? shard.capacity : 2,
            token: randomHex(16),
            ttl: TICKET_TTL_S,
            exp: Math.floor(now / 1000) + TICKET_TTL_S,
            reconnect_token: reconnect.token,
            reconnect_ttl: RECONNECT_TTL_S,
        };
        if (mode === 'p2p') ticket.relay_url = env.RELAY_URL || null;
        if (body && body.match_id != null) ticket.match_id = String(body.match_id).slice(0, 64);
        ticket.sig = await signTicket(ticket, env);
        await this.state.storage.put('seat:' + sub, { ticket, exp: now + SEAT_TTL_MS });
        await this.state.storage.put('reconnect:' + reconnect.sub, { ticket, sub, exp: now + RECONNECT_TTL_S * 1000 });
        return ticket;
    }

    async _assign(sub, body) {
        const shards = this._liveShards(await this.state.storage.get('shards'));
        const queue = await this.state.storage.get('queue') || [];
        const preferDedicated = body.mode !== 'p2p';
        if (preferDedicated) {
            const open = this._openShards(shards);
            if (open.length > 0) {
                const shard = open[0];
                shard.players += 1;
                await this.state.storage.put('shards', shards);
                const ticket = await this._makeTicket(sub, 'dedicated', shard, body);
                await this._wakeQueueIfWaiting(queue);
                return { ok: true, matched: true, ...ticket };
            }
        }
        // Dedicated shard full or unavailable: fall back to a 2P relay room unless opted out.
        if (body.allow_p2p !== false && body.mode !== 'dedicated') {
            const ticket = await this._makeTicket(sub, 'p2p', null, body);
            return { ok: true, matched: true, ...ticket };
        }
        // Dedicated-only / ranked: join the queue; an alarm drains it as shards free up.
        if (!queue.some(q => q.sub === sub)) {
            if (queue.length >= MAX_QUEUE) return { ok: false, error: 'match queue full' };
            queue.push({ sub, ts: Date.now(), mode: body.mode || 'dedicated', allow_p2p: false });
            await this.state.storage.put('queue', queue);
            await this.state.storage.setAlarm(Date.now() + QUEUE_ALARM_MS);
        }
        return { ok: true, queued: true, queue_position: queue.findIndex(q => q.sub === sub) + 1 };
    }

    async _wakeQueueIfWaiting(queue) {
        if (queue.length > 0) await this.state.storage.setAlarm(Date.now() + QUEUE_ALARM_MS);
    }

    async _flushQueue() {
        const queue = await this.state.storage.get('queue') || [];
        if (queue.length === 0) return;
        const shards = this._liveShards(await this.state.storage.get('shards'));
        const remaining = [];
        let changed = false;
        for (const q of queue) {
            const open = this._openShards(shards);
            if (open.length === 0) { remaining.push(q); continue; }
            const shard = open[0];
            shard.players += 1;
            changed = true;
            await this._makeTicket(q.sub, 'dedicated', shard, {});
        }
        if (changed) await this.state.storage.put('shards', shards);
        await this.state.storage.put('queue', remaining);
        if (remaining.length > 0) await this.state.storage.setAlarm(Date.now() + QUEUE_ALARM_MS);
    }
}
