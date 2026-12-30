#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"

PORT=7788
BOTS=4
GODOT_BIN="${GODOT_BIN:-godot}"

if ! command -v "$GODOT_BIN" >/dev/null 2>&1; then
  echo "[ERROR] Godot not found ('$GODOT_BIN'). Install Godot 4 or set GODOT_BIN to its executable." >&2
  exit 1
fi

LAN=""
if command -v ip >/dev/null 2>&1; then
  LAN="$(ip -4 -o addr show 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | grep -E '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)' | tr '\n' ' ' || true)"
fi
if [ -z "$LAN" ] && command -v hostname >/dev/null 2>&1; then
  LAN="$(hostname -I 2>/dev/null | tr ' ' '\n' | grep -E '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)' | tr '\n' ' ' || true)"
fi
if [ -z "$LAN" ] && command -v ipconfig >/dev/null 2>&1; then
  LAN="$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || true)"
fi
LAN="$(echo "$LAN" | xargs || true)"

echo "============================================================"
echo "  CharOfLead - Local Dedicated ENet Server"
echo "============================================================"
echo "  Port     : $PORT"
echo "  Bots     : $BOTS"
echo "  Join     : 127.0.0.1:$PORT  (same PC)"
if [ -n "$LAN" ]; then echo "  LAN IPs  : $LAN"; else echo "  LAN IPs  : none auto-detected (run ipconfig / ifconfig)"; fi
echo "  Menu     : Host Local Match / Join Local IP"
echo "  Stop     : Press Ctrl+C"
echo "============================================================"
echo "  Launching headless Godot ENet server on port $PORT ..."
echo "============================================================"

exec "$GODOT_BIN" --headless --path . -- --server --port="$PORT" --bots="$BOTS"
