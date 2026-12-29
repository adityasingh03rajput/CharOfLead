# CharOfLead — 500 CCU Multiplayer Architecture (Decisions)

Audit baseline (Dec 2026): `NetworkManager.gd` is a 2-player WebSocket P2P host/client over `wss://sam3.onrender.com` with `server/relay_server.js` (Node `ws`, one `{hostWs, clientWs}` per 6-digit room). `Main.gd:_setup_network_authorities()` hardcodes host/client `player_id = 1/2` (`3 - pid`); `GameManager._health` is keyed `1/2`; `Player3D._input_pid = 1 if online`; per-player state is `_net_sync(pos, vel, _visual_yaw)` (`unreliable_ordered`). Glue walls, clones, attacks, mode and bombs are host-local only — none are replicated. `AIController.gd` already drives players through `get_virtual_input_3d()`, which is a useful foundation for server-side bots.

## 1. Server Topology & Session Shape

**Decision: 500 concurrent ACROSS match shards, not in one map. 16 shards × 32 players = 512 slots. Short lobby-based rounds that reset (Free Fire / Clash Squad lifecycle).**

- Why: the arena is a fixed 24×24 m maze with two fixed spawns and hard-coded 2-player state; 32-player BR rounds reuse it with more spawns and team/elimination rules. Gloo Wall's 3-wall cap, 200 HP, 22 s melt and 1 s throw cooldown are designed for short rounds (30 s lobby → ~5 min fight → 15 s result → reset).
- Lifecycle: `LOBBY` (bot fill / ready-up) → `MATCH` (round timer, shrinking safe zone optional) → `RESULT` → `RESET` (clear glue walls, bombs, clones, HP, respawn roster, new match ID).
- Path to GTA Online scale: later add a persistent hub/district service with interest management (only send entities within ~80 m of each client) and persistent player/world DB. Do NOT try to make the 24×24 arena host 500 players in one physics scene.

## 2. Godot Networking Stack

**Decision (500-CCU pilot): headless Godot dedicated server per 32-player shard using `ENetMultiplayerPeer` (UDP), plus a small Go/Node control plane for auth + matchmaking. Keep `WebSocketMultiplayerPeer` for 2-player room-code matches and a future HTML5/Web export.**

- Code reuse: running headless Godot lets `Player3D.gd`, `GlueWall.gd`, `WeaponFactory.gd`, `Bomb.gd`, `AIController.gd` and `Main.tscn` remain the single source of truth for movement, ray hits, Pym-gel slow, Gloo durability and crack stages. No parallel physics rewrite for the pilot.
- Transport split:
  - ENet (UDP): sharded matches, desktop/mobile builds. Channels: `unreliable_ordered` for 20–30 Hz transforms, `reliable_ordered` for hits, Gloo events, round/mode state.
  - WebSocket (TCP): existing 2P friend rooms (`NetworkManager.start_join` + `relay_server.js`) and optional Web/HTML5 build, using the same RPC layer.
- Capacity math: headless Godot shard with 32 CharacterBody3D + ≤96 glue walls + bots ≈ 120–200 MB RAM and ~20–35% of one vCPU at 30 Hz. 16 shards ≈ 2–3 GB RAM and 4–6 vCPU. Fits comfortably on 2–4 dedicated boxes.
- Path past 500 CCU / FF-GTA scale: replace the simulation core with a Go/Rust deterministic fixed-step server (30 Hz, no rendering, flat memory ~1–2 MB/player) and make Godot a pure client/presenter. Design RPC payloads as plain data now so that transition is a server swap, not a gameplay rewrite.

## 3. Authority & Combat Sync

**Movement: server-authoritative at 30 Hz with client-side prediction for the local player. Design the wire format server-authoritative from day 1; a v0.1 shortcut of client-owned transforms + server sanity checks is acceptable only to bootstrap testing.**

- Server clamps speed/boost/flight altitude, validates arena bounds, Gloo placement distance/cooldown/cap, and attack cooldowns; it can snap a client back on divergence (`correction` RPC with server tick + authoritative pos/vel).
- **Gloo Wall: server owns all authoritative state** — `owner_id`, `born`, `pos`, `yaw`, `hp=200`, `life=22`, `crack_stage`, 3-wall-per-player cap, 1 s cooldown.
  - Client F5 hold-preview, hand grenade, pitch/distance aim and throw arc are **local visual only**; on release the client sends `gloo_throw_request(locked_pos, yaw)`.
  - Server validates: distance 1.5–6.0 m from player, ground snap, obstruction ray, cooldown, alive cap (shatter oldest on 4th). Then broadcasts `gloo_spawn(id, owner, pos, yaw, born)` to the shard.
  - `WeaponFactory` / `Bomb` hits on walls are resolved on the server using authoritative ray/blast checks; server applies `damage_wall` and broadcasts `gloo_damage(id, hp, crack_stage)` and `gloo_shatter(id)` so every player sees identical cover, identical cracks and the same shatter moment.
  - Static `_make_ice_texture()` is cached per process, so up to 96 walls per shard share one 384×320 texture.
- **AI Bots: dedicated server runs `AIController.gd`** to fill empty slots (0–31 bots per shard). It already talks to `Player3D` through virtual inputs (`get_virtual_input_3d` / `ack_oneshot_3d`), so bots need no client peer; only their transform/combat events are broadcast. Server also owns bot Gloo walls, clones and attacks.

## 4. Backend Services & Infrastructure

**v1 pilot: guest session tokens + HTTP/WebSocket lobby service, single region Mumbai (`ap-south-1`). No accounts/inventory/rank for the pilot.**

- Auth: client generates a UUID stored in `user://`, control plane issues a short-lived HMAC-signed guest token; shard verifies token on connect. Anti-cheat baseline = token + per-connection rate limits + server validation, not account login.
- Matchmaking/control plane (Go or Node): `POST /match` → picks least-loaded shard or launches a headless Godot process with `--shard <id> --region ap-south-1 --max 32`, returns `{host, port, token, match_id}`; owns lobby ready-up, shard health/heartbeats, and scaling (launch shards on demand, retire empty ones).
- Growth path: **Nakama** (self-hosted Go) when accounts, rank, inventory, friends and lobby/matchmaker are needed — it can orchestrate headless Godot shard processes and provides leaderboards/storage. Managed alternatives: PlayFab or Supabase + custom allocator.
- Budget (500 CCU pilot, Mumbai or nearby): 16 shards on 2–4 dedicated vCPU VMs (e.g. 2× Hetzner CCX33 / 1–2× AWS c7i.2xlarge) + 1 small control-plane VM ≈ $70–150/month (₹6k–12k) including bandwidth. 2k CCU ≈ 4× shard count on a container autoscaler. 10k+ CCU in one world = Go/Rust sim + district sharding + interest management.

## CharOfLead refactor checklist (2-player → N-player)

1. `NetworkManager.gd`: replace `remote_peer_id` / `3 - local_pid` with a `peer_id → player_id` roster; add `ENetMultiplayerPeer` option and `send_*` helpers; keep WebSocket path for 2P rooms.
2. `Main.gd`: `_setup_network_authorities()` must spawn one `Player3D` per roster entry and call `set_multiplayer_authority(peer_id)` per node; `_rpc_sync_full_match_state` → snapshot broadcast; add lobby/match lifecycle.
3. `GameManager.gd`: `_health` and team/round state keyed `player_id` (1..32) instead of 1/2.
4. `Player3D.gd`: `_input_pid` must come from `is_multiplayer_authority()`, not hardcoded `1`; add prediction + server correction; F5 preview/hand-grenade stays client-only; `_throw_glue_grenade()` sends `gloo_throw_request` on release (Smart Throw still works locally then sends the same request).
5. `GlueWall.gd`: add `serialize_state()` / `apply_state()` for `hp`, `life`, `born`, `pos`, `yaw`, `crack_stage`; `damage_wall` and `shatter` only from server on network matches.
6. `WeaponFactory.gd` / `Bomb.gd`: hit/blast resolution on the server; other clients render VFX from broadcast events.
7. `AIController.gd`: instantiate only on the dedicated server; keep virtual-input interface.
8. `server/relay_server.js`: keep for 2P room codes; add the control-plane service separately.
