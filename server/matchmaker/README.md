# CharOfLead Matchmaker (Cloudflare Worker + Durable Object)

Free-tier control plane only. Never proxies game traffic — clients receive signed
tickets and connect to dedicated ENet shards over UDP (`shard_ip:shard_port`) or
join a 2P WebSocket relay room.

## Deploy
```sh
cd server/matchmaker
npx wrangler deploy
wrangler secret put MATCH_SECRET
```
`MATCH_SECRET` must match `server/relay_server.js`'s `MATCH_SECRET`; the Worker
fails closed (503) when it is missing. Set `ALLOWED_ORIGINS` and `RELAY_URL` in
`wrangler.toml` to your real deployment values.

## Endpoints
- `GET /health` — liveness
- `GET /auth/guest` — signed guest token (compatible with `relay_server.js`)
- `POST /shard/heartbeat` — `{id, ip, port, capacity, players, region}`, authenticated with `SHARD_SECRET` or `MATCH_SECRET`
- `POST /match` — guest-auth; allocated signed ticket `{mode, room, shard_ip, shard_port, capacity, token, ttl, exp, reconnect_token, sig}` or `{queued:true, queue_position}`
- `GET /match/status?token=` — poll for a seat after queueing
- `POST /match/cancel` — leave queue
- `GET /lobby` — aggregate counts only (no room codes or shard IPs)

Game traffic goes direct to the shard; Cloudflare only issues/matches tickets.
