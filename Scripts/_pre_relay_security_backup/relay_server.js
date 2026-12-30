// DiWall Cloud Relay Server (Node.js WebSocket Broker + Match Control Plane)
// Hardened: fail-closed HMAC auth, guest tokens, per-IP/per-connection rate limits,
// payload caps, ping/pong heartbeat, aggregate-only /lobby, restricted CORS,
// no public room codes or shard IPs. 2P room-code WebSocket envelope preserved.
// Pure ticket/token helpers accept `env` so a Cloudflare Worker + Durable Object
// can reuse them verbatim to mint/verify tickets from DO-held room state.

const { WebSocketServer } = require('ws');
const http = require('http');
const crypto = require('crypto');

const PORT = Number(process.env.PORT || 8080);
const DEFAULT_SHARD_IP = process.env.MATCH_SHARD_IP || '127.0.0.1';
const DEFAULT_SHARD_PORT = Number(process.env.MATCH_SHARD_PORT || 7788);
const DEFAULT_TTL = Number(process.env.MATCH_TTL || 120);
const MATCH_SECRET = String(process.env.MATCH_SECRET || '').trim();
if (!MATCH_SECRET) {
    console.error('FATAL: MATCH_SECRET environment variable is required (fail-closed).');
    process.exit(1);
}

const ALLOWED_ORIGINS = String(process.env.ALLOWED_ORIGINS ||
    'https://perchance.org,http://localhost:8080,http://127.0.0.1:8080')
    .split(',').map(s => s.trim()).filter(Boolean);
const MAX_HTTP_BODY = 8 * 1024;
const MAX_WS_PAYLOAD = 16 * 1024;
const MAX_CONNECTIONS = Number(process.env.MAX_CONNECTIONS || 256);
const MAX_CONNECTIONS_PER_IP = Number(process.env.MAX_CONNECTIONS_PER_IP || 16);
const MAX_ROOMS = Number(process.env.MAX_ROOMS || 64);
const HTTP_RATE_WINDOW_MS = 60 * 1000;
const HTTP_RATE_MAX = Number(process.env.HTTP_RATE_MAX || 60);
const WS_MSG_WINDOW_MS = 1000;
const WS_MSG_MAX = Number(process.env.WS_MSG_MAX || 40);
const WS_BURST_MAX = WS_MSG_MAX * 2;
const PING_INTERVAL_MS = Number(process.env.PING_INTERVAL_MS || 15000);
const TOKEN_TTL = Number(process.env.TOKEN_TTL || 600);
const ROOM_EMPTY_TTL_MS = 5 * 60 * 1000;

function requireSecret(env = {}) {
    const secret = String(env.MATCH_SECRET || MATCH_SECRET || '').trim();
    if (!secret) throw new Error('MATCH_SECRET is required (fail-closed)');
    return secret;
}

function hmacHex(payload, secret) {
    return crypto.createHmac('sha256', requireSecret(typeof secret === 'string' ? { MATCH_SECRET: secret } : secret))
        .update(payload).digest('hex');
}

function safeEqual(a, b) {
    const x = Buffer.from(String(a || ''), 'utf8');
    const y = Buffer.from(String(b || ''), 'utf8');
    return x.length === y.length && crypto.timingSafeEqual(x, y);
}

// ── Pure ticket/token helpers (shared with a Cloudflare Worker / Durable Object) ──
function signTicket(ticket, secret) {
    const body = [ticket.room, ticket.shard_ip, ticket.shard_port, ticket.token, ticket.ttl, ticket.exp].join(':');
    return hmacHex(body, secret || MATCH_SECRET);
}

function issueMatchTicket(room, env = {}) {
    const ttl = Number(env.MATCH_TTL || DEFAULT_TTL);
    const exp = Math.floor(Date.now() / 1000) + ttl;
    const ticket = {
        room: String(room),
        shard_ip: String(env.MATCH_SHARD_IP || DEFAULT_SHARD_IP),
        shard_port: Number(env.MATCH_SHARD_PORT || DEFAULT_SHARD_PORT),
        token: crypto.randomBytes(16).toString('hex'),
        ttl,
        exp,
    };
    ticket.sig = signTicket(ticket, requireSecret(env));
    return ticket;
}

function verifyMatchTicket(ticket, env = {}) {
    if (!ticket || !ticket.room || !ticket.token || !ticket.sig) return false;
    if (Number(ticket.exp || 0) < Math.floor(Date.now() / 1000)) return false;
    const expected = signTicket({
        room: ticket.room,
        shard_ip: ticket.shard_ip,
        shard_port: Number(ticket.shard_port),
        token: ticket.token,
        ttl: Number(ticket.ttl),
        exp: Number(ticket.exp),
    }, requireSecret(env));
    return safeEqual(expected, ticket.sig);
}

function issueGuestToken(env = {}) {
    const ttl = Number(env.TOKEN_TTL || TOKEN_TTL);
    const exp = Math.floor(Date.now() / 1000) + ttl;
    const sub = 'guest-' + crypto.randomBytes(12).toString('hex');
    const sig = hmacHex(`${sub}:${exp}:${ttl}`, requireSecret(env));
    const token = Buffer.from(JSON.stringify({ sub, exp, ttl, sig })).toString('base64url');
    return { token, exp, ttl };
}

function verifyGuestToken(token, env = {}) {
    if (!token || typeof token !== 'string' || token.length > 1024) return false;
    try {
        const p = JSON.parse(Buffer.from(token, 'base64url').toString('utf8'));
        if (!p || typeof p.sub !== 'string' || !/^guest-[0-9a-f]{24}$/.test(p.sub)) return false;
        if (Number(p.exp || 0) < Math.floor(Date.now() / 1000)) return false;
        return safeEqual(hmacHex(`${p.sub}:${Number(p.exp)}:${Number(p.ttl)}`, requireSecret(env)), p.sig);
    } catch (_) {
        return false;
    }
}

if (typeof module !== 'undefined' && module.exports) {
    module.exports = { signTicket, issueMatchTicket, verifyMatchTicket, issueGuestToken, verifyGuestToken };
}

// ── Runtime state + limits ────────────────────────────────────────────────────
const rooms = new Map();       // roomCode -> { hostWs, clientWs, createdAt, shardIp, shardPort, lastActivity }
const wsTicketRooms = new Map(); // ws -> roomCode
const httpRate = new Map();    // ip -> [windowStart, count]
const ipConns = new Map();     // ip -> Set<ws>
let connectionCount = 0;

function clientIp(req) {
    return String(req.socket && req.socket.remoteAddress || 'unknown');
}
function tokenFromReq(req) {
    const auth = String(req.headers.authorization || '');
    if (auth.toLowerCase().startsWith('bearer ')) return auth.slice(7).trim();
    if (req.headers['x-match-token']) return String(req.headers['x-match-token']).trim();
    try {
        const u = new URL(req.url || '/', 'http://localhost');
        return u.searchParams.get('token') || '';
    } catch (_) {
        return '';
    }
}
function checkHttpRate(ip) {
    const now = Date.now();
    let rec = httpRate.get(ip);
    if (!rec || now - rec[0] >= HTTP_RATE_WINDOW_MS) rec = [now, 0];
    rec[1] += 1;
    httpRate.set(ip, rec);
    return rec[1] <= HTTP_RATE_MAX;
}
function corsHeaders(req) {
    const origin = String(req.headers.origin || '');
    let allow = ALLOWED_ORIGINS[0] || '';
    for (const pattern of ALLOWED_ORIGINS) {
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
        'Access-Control-Allow-Headers': 'Content-Type, Authorization, X-Match-Token',
        'Content-Type': 'application/json; charset=utf-8',
        'X-Content-Type-Options': 'nosniff',
    };
}
function json(req, res, status, obj) {
    res.writeHead(status, corsHeaders(req));
    res.end(JSON.stringify(obj));
}
function generateRoomCode() {
    let code;
    do { code = String(crypto.randomInt(100000, 1000000)); } while (rooms.has(code));
    return code;
}
function sendJson(ws, obj) {
    if (ws && ws.readyState === 1) ws.send(JSON.stringify(obj));
}
function assignShard(ws, code) {
    const room = rooms.get(code);
    const ticket = issueMatchTicket(code, {
        MATCH_SHARD_IP: room ? room.shardIp : DEFAULT_SHARD_IP,
        MATCH_SHARD_PORT: room ? room.shardPort : DEFAULT_SHARD_PORT,
    });
    if (ws && !wsTicketRooms.has(ws)) wsTicketRooms.set(ws, code);
    sendJson(ws, { t: 'shard_assign', type: 'shard_assign', ...ticket });
    return ticket;
}
function readBody(req) {
    return new Promise((resolve) => {
        let raw = '';
        let tooBig = false;
        req.on('data', (chunk) => {
            if (raw.length + chunk.length > MAX_HTTP_BODY) {
                tooBig = true;
                req.destroy();
                return;
            }
            raw += chunk;
        });
        req.on('end', () => {
            if (tooBig) return resolve({ __tooBig: true });
            try { resolve(raw ? JSON.parse(raw) : {}); }
            catch (_) { resolve({ __invalidJson: true }); }
        });
        req.on('error', () => resolve({ __error: true }));
    });
}
function pruneRooms() {
    const now = Date.now();
    const rateCutoff = now - HTTP_RATE_WINDOW_MS * 5;
    for (const [ip, rec] of httpRate) if (rec[0] < rateCutoff) httpRate.delete(ip);
    for (const [code, room] of rooms.entries()) {
        const live = (room.hostWs && room.hostWs.readyState === 1) || (room.clientWs && room.clientWs.readyState === 1);
        if (!live && now - room.lastActivity > ROOM_EMPTY_TTL_MS) rooms.delete(code);
    }
}
const pruneTimer = setInterval(pruneRooms, 60000);
pruneTimer.unref();

// ── HTTP control plane ────────────────────────────────────────────────────────
const server = http.createServer(async (req, res) => {
    try {
        const url = new URL(req.url || '/', `http://${req.headers.host || 'localhost'}`);
        const ip = clientIp(req);
        const cors = corsHeaders(req);
        if (req.method === 'OPTIONS') {
            res.writeHead(204, cors);
            res.end();
            return;
        }
        if (!checkHttpRate(ip)) {
            json(req, res, 429, { ok: false, error: 'rate limited' });
            return;
        }
        if ((req.method === 'GET' || req.method === 'POST') && url.pathname === '/auth/guest') {
            json(req, res, 200, { ok: true, ...issueGuestToken() });
            return;
        }
        if (req.method === 'GET' && url.pathname === '/health') {
            json(req, res, 200, { ok: true });
            return;
        }
        const token = tokenFromReq(req);
        if (!verifyGuestToken(token)) {
            json(req, res, 401, { ok: false, error: 'auth required (fetch a token from GET /auth/guest)' });
            return;
        }
        if (req.method === 'GET' && url.pathname === '/lobby') {
            // Aggregate counts only: never expose room codes, player identities, or shard IPs.
            let open = 0, players = 0;
            for (const room of rooms.values()) {
                const h = !!(room.hostWs && room.hostWs.readyState === 1);
                const c = !!(room.clientWs && room.clientWs.readyState === 1);
                if (h || c) open++;
                players += (h ? 1 : 0) + (c ? 1 : 0);
            }
            json(req, res, 200, { ok: true, open_rooms: open, players });
            return;
        }
        if (req.method === 'POST' && url.pathname === '/match') {
            const body = await readBody(req);
            if (body.__invalidJson || body.__tooBig) {
                json(req, res, 400, { ok: false, error: 'invalid JSON' });
                return;
            }
            let code = String(body.room || '').trim();
            if (code) {
                if (!/^\d{6}$/.test(code)) {
                    json(req, res, 400, { ok: false, error: 'room must be a 6-digit code' });
                    return;
                }
                if (!rooms.has(code)) {
                    if (rooms.size >= MAX_ROOMS) {
                        json(req, res, 503, { ok: false, error: 'rooms full' });
                        return;
                    }
                    rooms.set(code, {
                        hostWs: null, clientWs: null, lastActivity: Date.now(),
                        shardIp: DEFAULT_SHARD_IP, shardPort: DEFAULT_SHARD_PORT,
                    });
                }
            } else {
                for (const [existing, room] of rooms.entries()) {
                    if (!room.hostWs || !room.clientWs) { code = existing; break; }
                }
                if (!code) {
                    if (rooms.size >= MAX_ROOMS) {
                        json(req, res, 503, { ok: false, error: 'rooms full' });
                        return;
                    }
                    code = generateRoomCode();
                    rooms.set(code, {
                        hostWs: null, clientWs: null, lastActivity: Date.now(),
                        shardIp: DEFAULT_SHARD_IP, shardPort: DEFAULT_SHARD_PORT,
                    });
                }
            }
            const ticket = assignShard(null, code);
            json(req, res, 200, { ok: true, ...ticket });
            return;
        }
        json(req, res, 404, { ok: false, error: 'not found' });
    } catch (e) {
        console.error('HTTP error:', e);
        if (!res.headersSent) json(req, res, 500, { ok: false, error: 'server error' });
    }
});

// ── Authenticated WebSocket upgrade + hardened broker ─────────────────────────
const wss = new WebSocketServer({
    server,
    maxPayload: MAX_WS_PAYLOAD,
    verifyClient: (info) => {
        const ip = clientIp(info.req);
        if (connectionCount >= MAX_CONNECTIONS) return false;
        const peers = ipConns.get(ip);
        if (peers && peers.size >= MAX_CONNECTIONS_PER_IP) return false;
        const token = tokenFromReq(info.req);
        return verifyGuestToken(token) && checkHttpRate(ip);
    },
});

wss.on('connection', (ws, req) => {
    const ip = clientIp(req);
    connectionCount++;
    let peers = ipConns.get(ip);
    if (!peers) { peers = new Set(); ipConns.set(ip, peers); }
    peers.add(ws);
    let currentRoom = null;
    let isHost = false;
    let isAlive = true;
    let msgWindowStart = Date.now();
    let msgCount = 0;
    let lastPing = Date.now();

    ws.on('pong', () => { isAlive = true; });
    const pingTimer = setInterval(() => {
        if (!isAlive) { ws.terminate(); return; }
        if (Date.now() - lastPing > PING_INTERVAL_MS * 3) { ws.terminate(); return; }
        isAlive = false;
        lastPing = Date.now();
        try { ws.ping(); } catch (_) { ws.terminate(); }
    }, PING_INTERVAL_MS);

    function reject(message) {
        sendJson(ws, { type: 'error', message });
        ws.close(1008, message);
    }
    function allowMessage() {
        const now = Date.now();
        if (now - msgWindowStart >= WS_MSG_WINDOW_MS) { msgWindowStart = now; msgCount = 0; }
        msgCount++;
        if (msgCount > WS_BURST_MAX) { reject('message rate limit'); return false; }
        return true;
    }
    function cleanup() {
        clearInterval(pingTimer);
        wsTicketRooms.delete(ws);
        connectionCount = Math.max(0, connectionCount - 1);
        if (peers) {
            peers.delete(ws);
            if (peers.size === 0) ipConns.delete(ip);
        }
        if (currentRoom && rooms.has(currentRoom)) {
            const room = rooms.get(currentRoom);
            room.lastActivity = Date.now();
            if (isHost) {
                if (room.clientWs && room.clientWs.readyState === 1) sendJson(room.clientWs, { type: 'peer_disconnected' });
                rooms.delete(currentRoom);
            } else {
                room.clientWs = null;
                if (room.hostWs && room.hostWs.readyState === 1) sendJson(room.hostWs, { type: 'peer_disconnected' });
            }
        }
    }

    ws.on('message', (message) => {
        try {
            if (!allowMessage()) return;
            if (message.length > MAX_WS_PAYLOAD) { reject('payload too large'); return; }
            const data = JSON.parse(message.toString());
            if (!data || typeof data !== 'object') { reject('invalid message'); return; }

            if (data.type === 'create_room') {
                if (currentRoom) { sendJson(ws, { type: 'error', message: 'already in a room' }); return; }
                if (rooms.size >= MAX_ROOMS) { sendJson(ws, { type: 'error', message: 'rooms full' }); return; }
                const code = generateRoomCode();
                rooms.set(code, {
                    hostWs: ws, clientWs: null, lastActivity: Date.now(),
                    shardIp: DEFAULT_SHARD_IP, shardPort: DEFAULT_SHARD_PORT,
                });
                currentRoom = code;
                isHost = true;
                sendJson(ws, { type: 'room_created', code });
                assignShard(ws, code);
                console.log(`Room ${code} created.`);
            }
            else if (data.type === 'join_room') {
                const code = String(data.code || '').trim();
                if (!/^\d{6}$/.test(code)) { sendJson(ws, { type: 'error', message: 'invalid room code' }); return; }
                const room = rooms.get(code);
                if (room && !room.clientWs && room.hostWs && room.hostWs.readyState === 1) {
                    room.clientWs = ws;
                    room.lastActivity = Date.now();
                    currentRoom = code;
                    isHost = false;
                    sendJson(ws, { type: 'room_joined', code });
                    assignShard(ws, code);
                    sendJson(room.hostWs, { type: 'peer_connected' });
                    console.log(`Client joined room ${code}.`);
                } else {
                    sendJson(ws, { type: 'error', message: 'Room not found or full' });
                }
            }
            else if (data.t === 'match_request' || data.t === 'shard_assign' || data.type === 'match_request') {
                if (currentRoom && rooms.has(currentRoom)) {
                    assignShard(ws, currentRoom);
                } else {
                    let code = null;
                    for (const [existing, room] of rooms.entries()) {
                        if (!room.clientWs && room.hostWs && room.hostWs.readyState === 1) { code = existing; break; }
                    }
                    if (!code) {
                        if (rooms.size >= MAX_ROOMS) { sendJson(ws, { type: 'error', message: 'rooms full' }); return; }
                        code = generateRoomCode();
                        rooms.set(code, {
                            hostWs: null, clientWs: null, lastActivity: Date.now(),
                            shardIp: DEFAULT_SHARD_IP, shardPort: DEFAULT_SHARD_PORT,
                        });
                    }
                    assignShard(ws, code);
                }
            }
            else if (data.type === 'relay') {
                if (!currentRoom) { sendJson(ws, { type: 'error', message: 'not in a room' }); return; }
                const room = rooms.get(currentRoom);
                const target = room && (isHost ? room.clientWs : room.hostWs);
                if (target && target.readyState === 1) {
                    room.lastActivity = Date.now();
                    sendJson(target, { type: 'relay', payload: data.payload });
                }
            }
            else {
                sendJson(ws, { type: 'error', message: 'unknown message type' });
            }
        } catch (e) {
            console.error('Error handling message:', e);
            reject('bad message');
        }
    });

    ws.on('close', cleanup);
    ws.on('error', () => { try { ws.terminate(); } catch (_) {} });
});

if (typeof require === 'undefined' || require.main === module) {
    server.listen(PORT, () => {
        console.log(`DiWall Cloud Relay Server listening on port ${PORT} (auth required)`);
    });
}
