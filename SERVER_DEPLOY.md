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
