# CharOfLead Dedicated Shard Server (Oracle Always Free ARM, ₹0)

## 1. Export the Linux ARM64 headless build

The preset `Linux Dedicated Server ARM64` (`export_presets.cfg`, `[preset.1]`) sets `dedicated_server=true`, `binary_format/architecture=2` (ARM64) and `custom_features="dedicated_server"`. It exports to `Build/CharOfLead_Server_ARM64` with visuals stripped where possible.

On a Linux ARM64 machine (Oracle Always Free ARM64 VM, 2 OCPU / 12 GB RAM) install Godot 4.7.2 export templates including the Linux ARM64 release template (`linux_release.2` for `4.7.2.stable`), then:

```bash
godot --headless --path . --export-release "Linux Dedicated Server ARM64" Build/CharOfLead_Server_ARM64
chmod +x Build/CharOfLead_Server_ARM64
```

Alternatively run directly from source on the server without exporting:

```bash
godot --headless --path . -- --server --port=7777
```

`--server` (or the `dedicated_server` feature tag on an exported build) auto-starts the match on `ENetMultiplayerPeer` (UDP), with up to 32 players (`MAX_PLAYERS=32`). `--bots=32` spawns AI bots for load testing.

## 2. Firewall (Oracle + OS)

Open UDP 7777 (or your chosen `--port`) in **both** Oracle Cloud VCN ingress rules and Ubuntu UFW:

```bash
sudo ufw allow 7777/udp
sudo ufw allow 22/tcp
sudo ufw enable
```

No Render/Replit/Other paid tier is required: clients connect directly to the shard's public IP:port via ENet/UDP.

## 3. systemd service

`/etc/systemd/system/charoflead-shard.service`:

```ini
[Unit]
Description=CharOfLead ENet dedicated shard
After=network-online.target
Wants=network-online.target

[Service]
WorkingDirectory=/opt/charoflead
ExecStart=/opt/charoflead/Build/CharOfLead_Server_ARM64 --server --port=7777
Restart=always
RestartSec=3
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
```

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now charoflead-shard
sudo systemctl status charoflead-shard
```

## 4. Wire matchmaking

`server/relay_server.js` (control plane: `GET /auth/guest`, `POST /match`, `GET /lobby`, authenticated WebSocket 2P rooms) issues HMAC-signed shard tickets `{room, shard_ip, shard_port, token, ttl, exp, sig}`. Set `MATCH_SECRET` (fail-closed), `MATCH_SHARD_IP`/`MATCH_SHARD_PORT`, `ALLOWED_ORIGINS` and `PORT`. The Cloudflare Worker + Durable Object matchmaker uses the same ticket signing helpers to assign free shards and recycle full ones.

Clients can point at a specific relay host with `MATCH_RELAY_URL=wss://relay.example.com` (or `project.godot` setting) and fetch guest tokens via `GET /auth/guest` before creating/joining rooms. No gameplay traffic goes through the Worker/relay on dedicated shards.

## 5. Verify a shard

```bash
# local smoke on the server
./Build/CharOfLead_Server_ARM64 --server --port=7777 --bots=32
```

## 6. Step 7 load numbers and shard count

Measured on a 12-logical-core Windows x64 host (single dedicated ENet shard,
Godot 4.7.2 headless), sampled over 10 s steady state with a counting UDP relay
in front of real ENet clients:

| Scenario | Server CPU | RAM | Wire bandwidth (measured) |
| --- | --- | --- | --- |
| 32 AI bots, 0 network clients | 13.8% of one core (1.1% of 12 cores) | 160.8 MB working set / 101 MB private, 20 threads | only ENet keepalive (no clients) |
| 28 AI bots + 4 real ENet clients = 32 players | 14.3% of one core (1.2% of 12 cores) | 160.7 MB working set / 100.6 MB private, 18 threads | 26.10 KB/s down (6.52 KB/s per client), 154 B/s up (38.5 B/s per client), 345 packets/s, 210 kbps total |

Binary delta snapshots run at 15 Hz, ~32 B/player plus header. A full 32-client
shard uses ~209 KB/s (~1.67 Mbps) server egress and ~1.2 KB/s client input;
CPU is dominated by AI ticks (~0.44% of one core per active bot).

**Recommended shard count: 6–8 dedicated shards × 32 players = 192–256 concurrent
authoritative players**, plus unlimited 2P WebSocket/P2P rooms as overflow.
The Cloudflare matchmaker Durable Object allows up to 64 registered shards
(45 s heartbeat TTL) and assigns the least-loaded healthy shard. Four to eight
Oracle Always Free ARM VMs (2 OCPU / 12 GB each) can host 1–2 shards each;
start with 6 shards (192 CCU) and register extra shards as demand grows.

