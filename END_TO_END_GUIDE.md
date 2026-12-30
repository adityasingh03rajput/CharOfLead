# CharOfLead End-to-End Guide (3 Tiers)

This guide covers running CharOfLead from a single offline machine up to the
500-player architecture. All numbers and commands below are verified on
`multiplayer-24july` (Godot 4.7.2, Node 24.8, Cloudflare Workers + Durable
Objects, Oracle Always Free ARM64). Azure is explicitly out of scope.

---

## Tier 1 — Local play and 2-player WebSocket rooms

### 1.1 Single machine (offline)
```cmd
"godot_console.exe" --path .
```
P1/Iron Man: WASD, Space, C/Ctrl, Shift, F, LMB/RMB, 1-5, Q/X/E/T, J/K/L, V/U/Z/B/Alt, F1/F2/F5/F6, H.
P2/Blue: numpad 8/5/4/6, "/" jump, "." fire, KP 1 clone, KP + then 1-9 body hop, F5 Glue Wall / F6 Smart Throw.
Full key legend is on the in-game help overlay (`H`) and main menu.

Headless regression probes (all must end with `DONE` and zero `SCRIPT ERROR` / `Parse Error` / `ERROR:` lines):
```cmd
"godot_console.exe" --headless --path . -- --aegis-smoke
"godot_console.exe" --headless --path . -- --glue-probe
"godot_console.exe" --headless --path . -- --glue-throw-probe
"godot_console.exe" --headless --path . -- --clone-probe
"godot_console.exe" --headless --path . -- --nplayer-probe
"godot_console.exe" --headless --path . -- --netsec-probe
"godot_console.exe" --headless --path . -- --probe-2d
"godot_console.exe" --headless --path . -- --menu-probe
```

### 1.2 Two-player online room via the hardened relay
Start the relay on a host with the UDP/TCP port reachable:
```cmd
set MATCH_SECRET=<long random string>
set ALLOWED_ORIGINS=https://perchance.org
set MATCH_SHARD_IP=<public ip of your future shard>
set MATCH_SHARD_PORT=7777
node server\relay_server.js
```
Clients connect with a 6-digit room code (default cloud relay is `wss://sam3.onrender.com`;
override with `MATCH_RELAY_URL=wss://your-host`). The relay issues short-lived HMAC
guest tokens from `GET /auth/guest`; every control message is authenticated,
CORS-restricted, and rate-limited. Gameplay is relayed over WebSocket for these
2-player rooms; dedicated shards use UDP instead.

---

## Tier 2 — Dedicated ENet shard (32 players per shard)

### 2.1 Run a shard
From source (Linux/macOS/Windows with Godot 4.7.2):
```bash
godot --headless --path . -- --server --port=7777
```
For production, export the ARM64 Linux headless build (`SERVER_DEPLOY.md` section 1):
```bash
godot --headless --path . --export-release "Linux Dedicated Server ARM64" Build/CharOfLead_Server_ARM64
chmod +x Build/CharOfLead_Server_ARM64
./Build/CharOfLead_Server_ARM64 --server --port=7777
```
Open **UDP 7777** in both the cloud firewall and OS firewall; clients connect
directly to the shard IP:port. One shard holds up to `MAX_PLAYERS = 32`.
`--bots=N` (0-31) spawns AI bots for load tests; `--netstat` prints live roster,
Health, snapshot stats, and spawned bodies every 2 s (3 cycles). `--netstat-hit=pid:amount`
applies an authority damage hit to verify replication in a multi-process test.

### 2.2 Connect clients directly
```cmd
"godot_console.exe" --headless --path . -- --client=127.0.0.1:7777
```
Use the host's public IP from another machine. Each client receives a PID from
the server (`_rpc_assign_role`), builds all roster bodies, sends 60 Hz NetBus
input, and receives 15 Hz binary delta snapshots (`~32 B/player`).

Verified 3-process ENet playtest (server + 2 clients, zero errors):
- server roster `[1, 2, 3]`; both clients spawn `3D=[1,2,3]` and `2D=[1,2,3]`.
- authority hit `pid=3, 25 dmg` → `hp={1:100.0, 2:100.0, 3:75.0}` on server and both clients.

### 2.3 Measured capacity (single shard, 12-core Windows x64, Godot 4.7.2 headless)
| Scenario | Server CPU | RAM | Wire traffic |
| --- | --- | --- | --- |
| 32 AI bots, 0 clients | 13.8% of 1 core (1.1% of 12) | 160.8 MB WS / 101 MB private | ENet keepalive only |
| 28 bots + 4 real ENet clients | 14.3% of 1 core (1.2% of 12) | 160.7 MB WS / 100.6 MB private | 26.10 KB/s down (6.52 KB/s/client), 154 B/s up, 345 packets/s, 210 kbps |

Full 32-client shard ≈ 209 KB/s (~1.67 Mbps) egress, ~1.2 KB/s client input per
player. Recommended: **6-8 shards × 32 = 192-256 authoritative players** on
4-8 Oracle Always Free ARM VMs (2 OCPU / 12 GB each), plus unlimited 2-player
WebSocket/P2P rooms as overflow.

---

## Tier 3 — Cloudflare control plane + scaled shards (500 CCU path)

```
Clients ──HTTPS──> Cloudflare Worker + MatchmakerDO ──signed ticket──> Client
   │                      ▲      │
   │                      │      └── POST /shard/heartbeat (SHARD_SECRET)
   └──UDP/ENet────────────┴──────────> Dedicated ENet shards (32 players each)
```

### 3.1 Deploy the matchmaker
Files: `server/matchmaker/{index.js, package.json, wrangler.toml, README.md}`.
Binding `MATCHMAKER` (Durable Object), `MAX_SHARDS = 64`, heartbeat TTL 45 s.

```bash
cd server/matchmaker
npm install
npx wrangler login
npx wrangler secret put MATCH_SECRET     # shared HMAC secret with relay_server.js
npx wrangler secret put SHARD_SECRET     # shared secret for shard heartbeats
npx wrangler deploy
```
Point clients at the deployed Worker by launching with
`--match --matchmaker=https://<your-worker>.<subdomain>.workers.dev` or by
setting `MATCHMAKER_URL` in the environment. `GET /health` and `GET /lobby`
return aggregate capacity only (never individual player data). `POST /match`
picks the least-loaded healthy shard, falls back to a 2P P2P room when allowed,
or queues the player with a reconnect token.

### 3.2 Register a shard
Each shard process (or a tiny sidecar on the VM) heartbeats every 15-30 s:
```
POST /shard/heartbeat
Authorization: Bearer <SHARD_SECRET>
{"ip":"<public ipv4>","port":7777,"players":0,"capacity":32}
```
The Worker rejects heartbeats without the shared secret, drops shards after
45 s without a heartbeat, and issues tickets signed with `MATCH_SECRET`
(verified by `relay_server.js` `verifyMatchTicket()`). No game traffic passes
through Cloudflare.

### 3.3 Client matchmaking flow
```cmd
"godot_console.exe" --path . -- --match --matchmaker=https://<your-worker>.<subdomain>.workers.dev
```
1. `GET /auth/guest` → signed guest token.
2. `POST /match` → `{mode:"dedicated", room, shard_ip, shard_port, capacity, ttl, token, reconnect_token, sig, queued}`.
3. `NetworkManager.connect_with_ticket()` → direct ENet connect to `shard_ip:shard_port` (or 2P relay for `mode:"p2p"`).
4. `_start_game()` → `notify_client_ready()` → full snapshot + gloo wall state sync, `_rpc_start_match`.
5. On disconnect, `request_match({"reconnect_token": ...})` re-joins the same room while the ticket is valid.

Quick local end-to-end check (without deploying):
```cmd
start /B node server\matchmaker\http_bridge.mjs
start /B "godot_console.exe" --headless --path . -- --server --port=7799 --bots=32
set MATCHMAKER_URL=http://127.0.0.1:8790
"godot_console.exe" --headless --path . -- --match-probe
```
Expected: `ticket mode=dedicated ...`, `connect err='' online=true transport=enet`,
`roster=[2 entries]`, `reconnect=true same_room=true`, `DONE`.
Unit checks for the Worker + Durable Object logic (20/20):
```cmd
set "NODE_PATH=%TEMP%\relay_check\node_modules"
set "MATCH_SECRET=mmlocaltestsecret"
node server\matchmaker\_mm_check.mjs
```

### 3.4 Scaling to 500 CCU
- 16 shards × 32 = 512 authoritative slots; register all 16 with the Worker
  (`MAX_SHARDS=64` supports up to 2048 authoritative slots).
- Spread shards across 4-8 Oracle Always Free ARM VMs (1-2 shards/VM, each
  2 OCPU / 12 GB); at the measured 14.3% of one core and 160 MB RAM per shard,
  an ARM VM has ample headroom for at least 2 shards.
- 2-player WebSocket/P2P rooms absorb overflow beyond dedicated capacity
  (`allow_p2p=true`, separate from 32-player dedicated shards).
- Optional WebRTC data-channel transport hook: `NetworkManager.attach_webrtc_peer(peer, room_code)`
  (signaling layer not implemented yet; ENet is the production path).

### 3.5 Troubleshooting
- `--netstat` on server + clients shows roster, spawned bodies, Health, round
  state, and snapshot counters; clients should show `spawned3d`/`spawned2d`
  equal to the full roster and `recv` increasing at ~15 Hz.
- If a client stays on the menu with `roster=[1]`, check that
  `NetworkManager.roster_changed` → `_on_roster_changed` is connected and that
  `NetworkManager._rpc_assign_role` arrived (the server unicasts the roster to
  avoid an ENet broadcast race).
- Legacy body RPCs are gated on `NetworkManager.is_peer_ready(peer_id)` (set
  after the client calls `_rpc_client_ready` from `_start_game()`), preventing
  "Node not found" log floods during client startup.
- `--match-probe` requires a fresh shard heartbeat (45 s TTL); restart
  `http_bridge.mjs` right before running the probe.
