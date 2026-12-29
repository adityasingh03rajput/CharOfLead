// DiWall Cloud Relay Server (Node.js WebSocket Broker + Match Control Plane)
// Allows two players anywhere in the world to join using a 6-digit Room Code over public internet.
// Step 4: adds GET /lobby, POST /match (signed shard tickets) and WS {"t":"shard_assign"}
// while keeping the existing 2P room-code WebSocket envelope byte-for-byte compatible.
// The pure ticket helpers below take an `env` object so a Cloudflare Worker + Durable Object
// can reuse them verbatim to mint/verify tickets from DO-held room state.

const { WebSocketServer } = require('ws');
const http = require('http');
const crypto = require('crypto');

const PORT = Number(process.env.PORT || 8080);
const DEFAULT_SHARD_IP = process.env.MATCH_SHARD_IP || '127.0.0.1';
const DEFAULT_SHARD_PORT = Number(process.env.MATCH_SHARD_PORT || 7788);
const DEFAULT_TTL = Number(process.env.MATCH_TTL || 120);
const MATCH_SECRET = process.env.MATCH_SECRET || crypto.randomBytes(32).toString('hex');

// ── Pure ticket helpers (shared with a future Cloudflare Worker / Durable Object) ──
function signTicket(ticket, secret) {
    const body = [ticket.room, ticket.shard_ip, ticket.shard_port, ticket.token, ticket.ttl, ticket.exp].join(':');
    return crypto.createHmac('sha256', secret || MATCH_SECRET).update(body).digest('hex');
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
    ticket.sig = signTicket(ticket, env.MATCH_SECRET || MATCH_SECRET);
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
    }, env.MATCH_SECRET || MATCH_SECRET);
    const a = Buffer.from(String(expected), 'utf8');
    const b = Buffer.from(String(ticket.sig), 'utf8');
    return a.length === b.length && crypto.timingSafeEqual(a, b);
}

if (typeof module !== 'undefined' && module.exports) {
    module.exports = { signTicket, issueMatchTicket, verifyMatchTicket };
}

const rooms = new Map(); // roomCode -> { hostWs, clientWs, createdAt, shardIp, shardPort }
const wsTicketRooms = new Map(); // ws -> roomCode (earliest room assigned to this socket)

function generateRoomCode() {
    return Math.floor(100000 + Math.random() * 900000).toString();
}

function sendJson(ws, obj) {
    if (ws && ws.readyState === 1) ws.send(JSON.stringify(obj));
}

function roomInfo(code, room) {
    return {
        room: code,
        host: !!(room.hostWs && room.hostWs.readyState === 1),
        client: !!(room.clientWs && room.clientWs.readyState === 1),
        players: (room.hostWs && room.hostWs.readyState === 1 ? 1 : 0) +
                 (room.clientWs && room.clientWs.readyState === 1 ? 1 : 0),
        shard_ip: room.shardIp || DEFAULT_SHARD_IP,
        shard_port: room.shardPort || DEFAULT_SHARD_PORT,
        created_at: room.createdAt,
        ttl: DEFAULT_TTL,
    };
}

function assignShard(ws, code) {
    const room = rooms.get(code);
    if (room) {
        room.shardIp = room.shardIp || DEFAULT_SHARD_IP;
        room.shardPort = room.shardPort || DEFAULT_SHARD_PORT;
    }
    const ticket = issueMatchTicket(code, {
        MATCH_SHARD_IP: room ? room.shardIp : DEFAULT_SHARD_IP,
        MATCH_SHARD_PORT: room ? room.shardPort : DEFAULT_SHARD_PORT,
    });
    if (ws && !wsTicketRooms.has(ws)) wsTicketRooms.set(ws, code);
    // Both `t` (control-plane convention) and `type` (existing relay envelope) are included.
    sendJson(ws, { t: 'shard_assign', type: 'shard_assign', ...ticket });
    return ticket;
}

function readBody(req) {
    return new Promise((resolve) => {
        let raw = '';
        req.on('data', (chunk) => {
            raw += chunk;
            if (raw.length > 65536) req.destroy();
        });
        req.on('end', () => {
            try { resolve(raw ? JSON.parse(raw) : {}); }
            catch (_) { resolve({ __invalidJson: true }); }
        });
        req.on('error', () => resolve({}));
    });
}

const CORS = {
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
    'Access-Control-Allow-Headers': 'Content-Type, Authorization',
    'Content-Type': 'application/json; charset=utf-8',
};

function json(res, status, obj) {
    res.writeHead(status, CORS);
    res.end(JSON.stringify(obj));
}

const server = http.createServer(async (req, res) => {
    const url = new URL(req.url || '/', `http://${req.headers.host || 'localhost'}`);
    if (req.method === 'OPTIONS') {
        res.writeHead(204, CORS);
        res.end();
        return;
    }
    if (req.method === 'GET' && url.pathname === '/lobby') {
        const list = [];
        for (const [code, room] of rooms.entries()) list.push(roomInfo(code, room));
        json(res, 200, { ok: true, rooms: list, shard_ip: DEFAULT_SHARD_IP, shard_port: DEFAULT_SHARD_PORT });
        return;
    }
    if (req.method === 'POST' && url.pathname === '/match') {
        const body = await readBody(req);
        if (body.__invalidJson) {
            json(res, 400, { ok: false, error: 'invalid JSON' });
            return;
        }
        let code = String(body.room || '').trim();
        if (code) {
            if (!/^\d{6}$/.test(code)) {
                json(res, 400, { ok: false, error: 'room must be a 6-digit code' });
                return;
            }
            if (!rooms.has(code)) rooms.set(code, {
                hostWs: null, clientWs: null, createdAt: Date.now(),
                shardIp: DEFAULT_SHARD_IP, shardPort: DEFAULT_SHARD_PORT,
            });
        } else {
            // Reuse the first open 2P room if one is waiting for a client; otherwise open a new one.
            for (const [existing, room] of rooms.entries()) {
                if (!room.hostWs || !room.clientWs) { code = existing; break; }
            }
            if (!code) {
                do { code = generateRoomCode(); } while (rooms.has(code));
                rooms.set(code, {
                    hostWs: null, clientWs: null, createdAt: Date.now(),
                    shardIp: DEFAULT_SHARD_IP, shardPort: DEFAULT_SHARD_PORT,
                });
            }
        }
        const ticket = assignShard(null, code);
        json(res, 200, { ok: true, ...ticket });
        return;
    }
    if (req.method === 'GET' && url.pathname === '/health') {
        json(res, 200, { ok: true, rooms: rooms.size });
        return;
    }
    res.writeHead(200, { 'Content-Type': 'text/plain' });
    res.end('DiWall Multiplayer Relay Server is Running!\n');
});

const wss = new WebSocketServer({ server });

wss.on('connection', (ws) => {
    let currentRoom = null;
    let isHost = false;

    ws.on('message', (message) => {
        try {
            const data = JSON.parse(message.toString());

            if (data.type === 'create_room') {
                const code = generateRoomCode();
                rooms.set(code, {
                    hostWs: ws, clientWs: null, createdAt: Date.now(),
                    shardIp: DEFAULT_SHARD_IP, shardPort: DEFAULT_SHARD_PORT,
                });
                currentRoom = code;
                isHost = true;
                sendJson(ws, { type: 'room_created', code });
                assignShard(ws, code);
                console.log(`Room ${code} created by host.`);
            }
            else if (data.type === 'join_room') {
                const code = data.code;
                const room = rooms.get(code);
                if (room && !room.clientWs) {
                    room.clientWs = ws;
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
                // Control-plane clients can request a signed shard assignment at any time.
                if (currentRoom && rooms.has(currentRoom)) {
                    assignShard(ws, currentRoom);
                } else {
                    let code = null;
                    for (const [existing, room] of rooms.entries()) {
                        if (!room.clientWs) { code = existing; break; }
                    }
                    if (!code) {
                        do { code = generateRoomCode(); } while (rooms.has(code));
                        rooms.set(code, {
                            hostWs: null, clientWs: null, createdAt: Date.now(),
                            shardIp: DEFAULT_SHARD_IP, shardPort: DEFAULT_SHARD_PORT,
                        });
                    }
                    assignShard(ws, code);
                }
            }
            else if (data.type === 'relay') {
                if (currentRoom) {
                    const room = rooms.get(currentRoom);
                    if (room) {
                        const target = isHost ? room.clientWs : room.hostWs;
                        if (target && target.readyState === 1) {
                            sendJson(target, { type: 'relay', payload: data.payload });
                        }
                    }
                }
            }
        } catch (e) {
            console.error('Error handling message:', e);
        }
    });

    ws.on('close', () => {
        wsTicketRooms.delete(ws);
        if (currentRoom && rooms.has(currentRoom)) {
            const room = rooms.get(currentRoom);
            if (isHost) {
                if (room.clientWs && room.clientWs.readyState === 1) {
                    sendJson(room.clientWs, { type: 'peer_disconnected' });
                }
                rooms.delete(currentRoom);
            } else {
                room.clientWs = null;
                if (room.hostWs && room.hostWs.readyState === 1) {
                    sendJson(room.hostWs, { type: 'peer_disconnected' });
                }
            }
        }
    });
});

if (typeof require === 'undefined' || require.main === module) {
    server.listen(PORT, () => {
        console.log(`DiWall Cloud Relay Server listening on port ${PORT}`);
    });
}
