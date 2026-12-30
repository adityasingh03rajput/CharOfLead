extends Node
## NetworkManager — transport-agnostic NetBus + 2-player P2P compatibility.
## Default transport is WebSocket/relay (unchanged MainMenu flow). ENet (UDP) is
## implemented for --server / --client=ip:port; WebRTC attaches via a signaling hook.
## Gameplay RPC payload schemas are untouched. NetBus carries typed envelopes:
##   {"t": message_type, "s": tick, "pid": sender_player_id, "d": payload}

signal connected
signal connection_failed
signal peer_disconnected
signal peer_left(pid: int, peer_id: int)
signal roster_changed(roster: Array)
signal netbus_message(type: String, payload: Dictionary, sender_peer: int, envelope: Dictionary)

const DEFAULT_PORT := 7777
const DEFAULT_CLOUD_SERVER := "wss://sam3.onrender.com"
const MAX_PLAYERS := 32

var is_online:       bool = false
var is_host:         bool = false
var is_game_started: bool = false
var _local_pid:      int  = 1    ## player id of this peer (1=Red, 2=Blue, 3..32=extra)
var remote_peer_id:  int  = 0    ## legacy 2P shortcut
var current_room_code: String = ""
var _relay_token: String = ""  ## short-lived guest token for hardened relay auth
var _relay_override: String = ""  ## per-match relay URL from a P2P ticket
var matchmaker_url: String = ""  ## optional explicit control-plane base URL
var match_ticket: Dictionary = {}
var reconnect_token: String = ""  ## signed 15-min token (reclaim seat after disconnect)
var _mm_guest_token: String = ""
var _match_cancelled: bool = false

var transport: String = "websocket"  ## "websocket" | "enet" | "webrtc"
var server_port: int = DEFAULT_PORT
var net_tick: int = 0

# Authoritative roster: pid <-> Godot MultiplayerAPI peer_id.
var _roster: Dictionary = {}       # pid (int) -> peer_id (int)
var _peer_to_pid: Dictionary = {}
var _ready_peers: Dictionary = {}  # clients that finished _start_game() and are ready for RPCs  # peer_id (int) -> pid (int)
var _local_bots: Dictionary = {}   # server-authored local bot PIDs (peer_id 1)
var last_local_error: String = ""  # shown by MainMenu after a failed direct ENet join
var _next_pid: int = 2
var _netbus_handlers: Dictionary = {}
# Step 2: per-peer NetBus flood protection.
const NETBUS_WINDOW_MSEC := 1000
const NETBUS_MAX_MSGS := 120
var _rx_msgs: Dictionary = {}      # peer_id -> [window_start_msec, count]

func get_peers() -> Array:
	if not is_online or multiplayer.multiplayer_peer == null:
		return []
	return multiplayer.get_peers()

func _check_rx_rate(peer_id: int) -> bool:
	var now := Time.get_ticks_msec()
	var rec: Array = _rx_msgs.get(peer_id, [0, 0])
	if now - int(rec[0]) >= NETBUS_WINDOW_MSEC:
		rec = [now, 1]
	else:
		rec[1] = int(rec[1]) + 1
	_rx_msgs[peer_id] = rec
	return int(rec[1]) <= NETBUS_MAX_MSGS


func _process(_delta: float) -> void:
	if is_online:
		net_tick += 1


## Player id of this peer. A function so Player3D can use
## `NetworkManager.local_pid() == player_id` for its `is_local` check.
func local_pid() -> int:
	return _local_pid


func set_local_pid(pid: int) -> void:
	_local_pid = clampi(pid, 1, MAX_PLAYERS)


# ── NetBus envelope + authority API ───────────────────────────────────────────

func make_envelope(t: String, payload: Dictionary = {}, pid: int = -1) -> Dictionary:
	return {"t": t, "s": net_tick, "pid": _local_pid if pid < 0 else pid, "d": payload}


## Sorted [{pid: int, peer_id: int}, ...]. Offline returns the local 2-player set
## so Main.gd can spawn both fighters identically in solo / split-screen / probe runs.
func get_roster() -> Array:
	if not is_online or (_roster.is_empty() and _local_bots.is_empty()):
		return [{"pid": 1, "peer_id": 1}, {"pid": 2, "peer_id": 1}]
	var out: Array = []
	for pid in _roster.keys():
		out.append({"pid": int(pid), "peer_id": int(_roster[pid])})
	if is_online and is_host:
		for pid in _local_bots.keys():
			out.append({"pid": int(pid), "peer_id": 1, "bot": true})
	out.sort_custom(func(a, b): return int(a["pid"]) < int(b["pid"]))
	return out


func get_peer_for_pid(pid: int) -> int:
	if is_online and is_host and _local_bots.has(pid):
		return 1
	return int(_roster.get(pid, 1))


func get_pid_for_peer(peer_id: int) -> int:
	return int(_peer_to_pid.get(peer_id, -1))


## Godot MultiplayerAPI authority for a player's body/input: the peer that owns
## `pid` in the roster (host for AI/bots and its own pid; the joining client for its pid).
func get_authority_peer(pid: int) -> int:
	if not is_online:
		return 1
	if _roster.has(pid):
		return int(_roster[pid])
	if pid == _local_pid:
		return multiplayer.get_unique_id()
	return 1


## True when this machine is the body/input authority for `pid` (defaults to local_pid).
func is_authority(pid: int = -1) -> bool:
	if not is_online:
		return true
	var p := _local_pid if pid < 0 else pid
	return get_authority_peer(p) == multiplayer.get_unique_id()


## The room/server authority (always MultiplayerAPI peer 1 for WS/ENet/WebRTC host).
func get_server_peer() -> int:
	return 1


func is_server_authority() -> bool:
	return is_host or not is_online


## Send a typed NetBus envelope to the room/server authority (peer 1).
## On the host this dispatches locally; on a client it goes over the active transport.
func send_to_authority(t: String, payload: Dictionary = {}, pid: int = -1) -> bool:
	return send_to_peer(get_server_peer(), t, payload, pid)


## Send a typed NetBus envelope to every connected remote peer.
func broadcast(t: String, payload: Dictionary = {}, pid: int = -1) -> void:
	if not is_online or multiplayer.multiplayer_peer == null:
		return
	var env := make_envelope(t, payload, pid)
	for peer_id in multiplayer.get_peers():
		rpc_id(int(peer_id), "_rpc_netbus", env)


## Host convenience: broadcast only to clients.
func send_to_clients(t: String, payload: Dictionary = {}, pid: int = -1) -> void:
	if is_host:
		broadcast(t, payload, pid)


func send_to_peer(peer_id: int, t: String, payload: Dictionary = {}, pid: int = -1) -> bool:
	if peer_id <= 0:
		return false
	if not is_online or multiplayer.multiplayer_peer == null:
		return false
	var env := make_envelope(t, payload, pid)
	if peer_id == multiplayer.get_unique_id():
		_dispatch_netbus(env, peer_id)
		return true
	rpc_id(peer_id, "_rpc_netbus", env)
	return true


## Unreliable ordered NetBus carrier for high-frequency state snapshots.
func send_to_peer_unreliable(peer_id: int, t: String, payload: Dictionary = {}, pid: int = -1) -> bool:
	if peer_id <= 0:
		return false
	if not is_online or multiplayer.multiplayer_peer == null:
		return false
	var env := make_envelope(t, payload, pid)
	if peer_id == multiplayer.get_unique_id():
		_dispatch_netbus(env, peer_id)
		return true
	rpc_id(peer_id, "_rpc_netbus_unrel", env)
	return true


func register_handler(t: String, cb: Callable) -> void:
	_netbus_handlers[t] = cb


func unregister_handler(t: String) -> void:
	_netbus_handlers.erase(t)


func is_registered_netbus_handler(t: String) -> bool:
	return _netbus_handlers.has(t)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_netbus(envelope: Dictionary) -> void:
	var sender := multiplayer.get_remote_sender_id()
	if sender > 0 and not _check_rx_rate(sender):
		return
	_dispatch_netbus(envelope, sender)


@rpc("any_peer", "call_remote", "unreliable_ordered")
func _rpc_netbus_unrel(envelope: Dictionary) -> void:
	var sender := multiplayer.get_remote_sender_id()
	if sender > 0 and not _check_rx_rate(sender):
		return
	_dispatch_netbus(envelope, sender)


func _dispatch_netbus(envelope: Dictionary, sender_peer: int) -> void:
	if not (envelope is Dictionary) or not envelope.has("t"):
		return
	var t := str(envelope["t"])
	var payload: Dictionary = envelope.get("d", {}) if envelope.get("d", {}) is Dictionary else {}
	if t == "roster" and not is_host:
		var incoming: Array = payload.get("roster", [])
		if incoming is Array:
			_roster.clear()
			_peer_to_pid.clear()
			for entry in incoming:
				if entry is Dictionary and entry.has("pid") and entry.has("peer_id"):
					var ep := int(entry["peer_id"])
					var epid := int(entry["pid"])
					if ep == 1 and entry.get("bot", false) == true:
						_roster[epid] = ep
					else:
						_register_pid(epid, ep, false)
		roster_changed.emit(get_roster())
	if "--netbus-debug" in OS.get_cmdline_user_args() or "--netbus-debug" in OS.get_cmdline_args():
		print("[NETBUS] t=%s s=%d pid=%d from=%d is_host=%s roster=%s" % [t, int(envelope.get("s", -1)), int(envelope.get("pid", -1)), sender_peer, str(is_host), str(get_roster())])
	netbus_message.emit(t, payload, sender_peer, envelope)
	if _netbus_handlers.has(t):
		var cb: Callable = _netbus_handlers[t]
		if cb.is_valid():
			cb.call(t, payload, sender_peer, envelope)


# ── Roster bookkeeping ────────────────────────────────────────────────────────

func _register_pid(pid: int, peer_id: int, emit_signal: bool = true) -> void:
	if pid <= 0 or peer_id <= 0:
		return
	_roster[pid] = peer_id
	_peer_to_pid[peer_id] = pid
	if emit_signal:
		roster_changed.emit(get_roster())


func allocate_pid(peer_id: int) -> int:
	if _peer_to_pid.has(peer_id):
		return int(_peer_to_pid[peer_id])
	while _next_pid <= MAX_PLAYERS and (_roster.has(_next_pid) or _local_bots.has(_next_pid)):
		_next_pid += 1
	if _next_pid > MAX_PLAYERS:
		return -1
	var pid := _next_pid
	_next_pid += 1
	_register_pid(pid, peer_id)
	return pid


## Server-authored bot fill: reserve PIDs (peer 1) so clients see and sync the
## same roster without going through the matchmaker.
func set_local_bots(count: int) -> void:
	var desired := {}
	var n := clampi(count, 0, MAX_PLAYERS - maxi(_roster.size(), 1))
	var pid := 2
	while desired.size() < n and pid <= MAX_PLAYERS:
		if not _roster.has(pid):
			desired[pid] = true
		pid += 1
	_apply_local_bots(desired)


func set_local_bot_pids(pids: Array) -> void:
	var desired := {}
	for item in pids:
		var p := int(item)
		if p <= 1 or p > MAX_PLAYERS or _roster.has(p) or p == _local_pid:
			continue
		desired[p] = true
		if desired.size() >= MAX_PLAYERS - maxi(_roster.size(), 1):
			break
	_apply_local_bots(desired)


func _apply_local_bots(desired: Dictionary) -> void:
	if not is_online or not is_host:
		return
	if desired.size() == _local_bots.size() and desired.keys() == _local_bots.keys():
		return
	_local_bots = desired
	if GameManager:
		GameManager.bot_pids.clear()
		for bp in _local_bots.keys():
			GameManager.set_bot(int(bp), true)
	roster_changed.emit(get_roster())
	broadcast("roster", {"roster": get_roster(), "server_pid": _local_pid,
		"map": GameManager.selected_map if GameManager else 0})


func _assign_role_to_peer(peer_id: int, pid: int, map_id: int = 0) -> void:
	remote_peer_id = peer_id
	# Legacy RPC kept intact: 2P clients/Main.gd still receive the same payload.
	rpc_id(peer_id, "_rpc_assign_role", pid, map_id)
	# NetBus roster keeps every peer's pid <-> peer_id map in sync for N players.
	var roster_payload := {"roster": get_roster(), "server_pid": _local_pid, "map": map_id}
	broadcast("roster", roster_payload)
	# Unicast too: the fresh peer is not always in multiplayer.get_peers() yet.
	send_to_peer(peer_id, "roster", roster_payload)


# ── Transport factory (clean hooks: websocket / enet / webrtc) ────────────────

func set_transport(kind: String) -> void:
	var k := kind.strip_edges().to_lower()
	if k in ["websocket", "ws", "wss"]:
		transport = "websocket"
	elif k == "enet":
		transport = "enet"
	elif k in ["webrtc", "web_rtc"]:
		transport = "webrtc"


func is_websocket() -> bool: return transport == "websocket"
func is_enet() -> bool: return transport == "enet"
func is_webrtc() -> bool: return transport == "webrtc"


## Returns {"peer": MultiplayerPeer|null, "port": int, "error": String}.
func _create_peer(kind: String, is_server: bool, target: String = "", port: int = DEFAULT_PORT, exact_port: bool = false) -> Dictionary:
	set_transport(kind)
	if transport == "webrtc":
		return {"peer": null, "port": port, "error": "WebRTC requires a signaling-provided WebRTCMultiplayerPeer; call attach_webrtc_peer()."}

	var peer: MultiplayerPeer
	var err: int
	if transport == "enet":
		var ep := ENetMultiplayerPeer.new()
		if is_server:
			err = ep.create_server(port, MAX_PLAYERS, 1, 0, 0)
			if err != OK and not exact_port:
				for alt_port in range(port + 1, port + 11):
					err = ep.create_server(alt_port, MAX_PLAYERS, 1, 0, 0)
					if err == OK:
						port = alt_port
						break
			if err != OK:
				return {"peer": null, "port": port, "error": "Port %d is busy (ENet error %d)." % [port, err]}
		else:
			err = ep.create_client(target, port, 1, 0, 0)
		if err != OK:
			return {"peer": null, "port": port, "error": "ENet %s failed (error %d)" % ["server" if is_server else "client", err]}
		peer = ep
	else:
		var wp := WebSocketMultiplayerPeer.new()
		if is_server:
			err = wp.create_server(port)
			if err != OK:
				for alt_port in range(7778, 7788):
					err = wp.create_server(alt_port)
					if err == OK:
						port = alt_port
						break
			if err != OK:
				return {"peer": null, "port": port, "error": "Port occupied by another process. Please close previous instances."}
		else:
			var url := _resolve_ws_url(target, port)
			err = wp.create_client(url)
			if err != OK:
				return {"peer": null, "port": port, "error": "Cannot connect to %s" % url}
		peer = wp
	return {"peer": peer, "port": port, "error": ""}


func relay_base_url() -> String:
	if _relay_override.strip_edges() != "":
		return _relay_override.strip_edges()
	for key in ["MATCH_RELAY_URL", "RELAY_URL"]:
		var v := OS.get_environment(key).strip_edges()
		if v != "":
			return v
	return ""


func relay_http_base() -> String:
	var base := relay_base_url()
	if base.begins_with("wss://"):
		return "https://" + base.trim_prefix("wss://")
	if base.begins_with("ws://"):
		return "http://" + base.trim_prefix("ws://")
	if base.begins_with("https://") or base.begins_with("http://"):
		return base.trim_suffix("/")
	return "https://sam3.onrender.com"


func set_relay_token(tok: String) -> void:
	_relay_token = tok.strip_edges()


## Fetch a short-lived signed guest token from the relay (required by hardened relay).
func fetch_relay_token() -> bool:
	var req := HTTPRequest.new()
	add_child(req)
	req.request(relay_http_base() + "/auth/guest", [], HTTPClient.METHOD_GET, "")
	var result: Array = await req.request_completed
	req.queue_free()
	if int(result[0]) != HTTPRequest.RESULT_SUCCESS:
		return false
	var body: String = str(result[3].get_string_from_utf8())
	var parsed: Variant = JSON.parse_string(body)
	if parsed is Dictionary and str(parsed.get("token", "")) != "":
		_relay_token = str(parsed["token"])
		return true
	return false


# ── Matchmaker (Cloudflare control plane; game traffic stays on ENet/UDP) ─────

func matchmaker_base() -> String:
	for key in ["MATCHMAKER_URL", "MATCHMAKER_HTTP"]:
		var v := OS.get_environment(key).strip_edges()
		if v != "":
			return v.trim_suffix("/")
	return matchmaker_url.strip_edges().trim_suffix("/")


func _mm_request(verb: String, path: String, body: Dictionary = {}, token: String = "") -> Dictionary:
	var base := matchmaker_base()
	if base == "":
		return {"ok": false, "error": "matchmaker not configured"}
	var req := HTTPRequest.new()
	add_child(req)
	var headers := ["Content-Type: application/json"]
	if token != "":
		headers.append("Authorization: Bearer " + token)
	var method := HTTPClient.METHOD_POST if verb == "POST" else HTTPClient.METHOD_GET
	var payload := JSON.stringify(body) if verb == "POST" else ""
	req.request(base + path, headers, method, payload)
	var result: Array = await req.request_completed
	req.queue_free()
	if int(result[0]) != HTTPRequest.RESULT_SUCCESS:
		return {"ok": false, "error": "HTTP error %d" % int(result[0])}
	var code := int(result[1])
	var parsed: Variant = JSON.parse_string(str(result[3].get_string_from_utf8()))
	if not (parsed is Dictionary):
		return {"ok": false, "error": "invalid JSON"}
	var data: Dictionary = parsed
	if code < 200 or code >= 300 or data.get("ok") != true:
		return {"ok": false, "error": str(data.get("error", "HTTP %d" % code)), "code": code}
	return {"ok": true, "code": code, "json": data}


## Request a signed match ticket: least-loaded dedicated shard first, 2P P2P
## fallback, or queue when dedicated-only capacity is full. Polls while queued.
## Returns {"ok": true, "ticket": {...}} or {"ok": false, "error": "..."}.
func request_match(opts: Dictionary = {}) -> Dictionary:
	_match_cancelled = false
	var guest := _mm_guest_token
	if guest == "":
		var gr := await _mm_request("GET", "/auth/guest")
		if gr.get("ok") != true:
			return gr
		guest = str(gr["json"].get("token", ""))
		_mm_guest_token = guest
	var payload: Dictionary = {}
	if opts.has("mode"):
		payload["mode"] = str(opts["mode"])
	if opts.has("allow_p2p"):
		payload["allow_p2p"] = bool(opts["allow_p2p"])
	if opts.has("reconnect_token"):
		payload["reconnect_token"] = str(opts["reconnect_token"])
	elif reconnect_token != "":
		payload["reconnect_token"] = reconnect_token
	var res := await _mm_request("POST", "/match", payload, guest)
	if res.get("ok") != true:
		return res
	var ticket: Dictionary = res["json"]
	var waits := 0
	while ticket.get("queued") == true and waits < 60:
		if _match_cancelled:
			return {"ok": false, "error": "cancelled"}
		await get_tree().create_timer(1.5).timeout
		var st := await _mm_request("GET", "/match/status?token=" + guest.uri_encode(), {}, guest)
		if st.get("ok") != true:
			return st
		ticket = st["json"]
		waits += 1
	if ticket.get("queued") == true:
		return {"ok": false, "error": "still queued", "queue_position": int(ticket.get("queue_position", 0))}
	if str(ticket.get("reconnect_token", "")) != "":
		reconnect_token = str(ticket["reconnect_token"])
	match_ticket = ticket
	return {"ok": true, "ticket": ticket}


func cancel_match() -> void:
	_match_cancelled = true
	if _mm_guest_token != "":
		await _mm_request("POST", "/match/cancel", {}, _mm_guest_token)


## Connect using a signed ticket. Dedicated tickets connect directly to
## shard_ip:shard_port with ENet/UDP; P2P tickets use the 2P relay room.
func connect_with_ticket(ticket: Dictionary) -> String:
	if ticket.is_empty():
		return "empty match ticket"
	var mode := str(ticket.get("mode", "dedicated"))
	var room := str(ticket.get("room", ""))
	if mode == "p2p":
		_relay_override = str(ticket.get("relay_url", ""))
		if not await fetch_relay_token():
			return "relay token failed"
		return connect_client("websocket", room, DEFAULT_PORT, room)
	var ip := str(ticket.get("shard_ip", ""))
	if ip == "":
		return "ticket missing shard_ip"
	return connect_client("enet", ip, int(ticket.get("shard_port", DEFAULT_PORT)), room)


func _resolve_ws_url(raw: String, port: int) -> String:
	var s := raw.strip_edges()
	if s.begins_with("ws://") or s.begins_with("wss://"):
		return s
	if s.contains("onrender.com") or s.contains("playit.gg") or s.contains("ngrok.io"):
		return "wss://%s" % s.trim_prefix("https://").trim_prefix("http://")
	if s.to_lower() in ["local", "localhost", "127.0.0.1", "0", "me"]:
		return "ws://127.0.0.1:%d" % port
	if s.contains("."):
		return "ws://%s:%d" % [s, port]
	var base := relay_base_url()
	if base == "":
		base = DEFAULT_CLOUD_SERVER
	var url := "%s?room=%s" % [base.trim_suffix("/"), s]
	if _relay_token != "":
		url += "&token=" + _relay_token.uri_encode()
	return url


## WebRTC hook: pass a WebRTCMultiplayerPeer built by your signaling layer.
func attach_webrtc_peer(peer: WebRTCMultiplayerPeer, room_code: String = "") -> String:
	stop()
	set_transport("webrtc")
	multiplayer.multiplayer_peer = peer
	_connect_multiplayer_signals()
	is_online = true
	is_host   = false
	current_room_code = room_code
	net_tick = 0
	return ""


func _connect_multiplayer_signals() -> void:
	if not multiplayer.peer_connected.is_connected(_on_peer_connected):
		multiplayer.peer_connected.connect(_on_peer_connected)
	if not multiplayer.peer_disconnected.is_connected(_on_peer_disconnected):
		multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	if not multiplayer.connected_to_server.is_connected(_on_connected_to_server):
		multiplayer.connected_to_server.connect(_on_connected_to_server)
	if not multiplayer.connection_failed.is_connected(_on_connection_failed):
		multiplayer.connection_failed.connect(_on_connection_failed)


# ── Start / join / stop ───────────────────────────────────────────────────────

## Start a server. kind: "websocket" | "enet". chosen_role applies to WebSocket host.
func start_server(kind: String = "websocket", chosen_role: int = 0, port: int = DEFAULT_PORT, room_code: String = "", exact_port: bool = false) -> String:
	stop()
	last_local_error = ""
	if room_code.strip_edges() != "":
		current_room_code = room_code.strip_edges()
	else:
		generate_random_room_code()
	_local_pid = (randi_range(1, 2) if chosen_role == 0 else chosen_role) if kind == "websocket" and chosen_role in [1, 2] else 1
	var created := _create_peer(kind, true, "", port, exact_port)
	if created["error"] != "":
		return created["error"]
	multiplayer.multiplayer_peer = created["peer"]
	server_port = int(created["port"])
	_connect_multiplayer_signals()
	is_online = true
	is_host   = true
	net_tick  = 0
	_roster.clear()
	_peer_to_pid.clear()
	_next_pid = 2 if _local_pid == 1 else 1
	_register_pid(_local_pid, multiplayer.get_unique_id(), false)
	return ""


## Start as WebSocket host (MainMenu compatibility wrapper).
func start_host(chosen_role: int = 0, port: int = DEFAULT_PORT) -> String:
	return start_server("websocket", chosen_role, port)


## Connect as a client. kind "enet" takes ip:port; "websocket" takes code/IP/URL.
func connect_client(kind: String, target: String, port: int = DEFAULT_PORT, room_code: String = "") -> String:
	stop()
	last_local_error = ""
	save_last_code(target)
	var created := _create_peer(kind, false, target, port)
	if created["error"] != "":
		return created["error"]
	multiplayer.multiplayer_peer = created["peer"]
	server_port = int(created["port"])
	_connect_multiplayer_signals()
	is_online      = true
	is_host        = false
	remote_peer_id = 1
	current_room_code = room_code if room_code.strip_edges() != "" else target.strip_edges()
	net_tick = 0
	_roster.clear()
	_peer_to_pid.clear()
	return ""


## Join by Room Code (MainMenu compatibility wrapper).
func start_join(code_or_ip: String, port: int = DEFAULT_PORT) -> String:
	return connect_client("websocket", code_or_ip, port)


## Alias used by MainMenu.gd's join button.
func start_client(code_or_ip: String, port: int = DEFAULT_PORT) -> String:
	return start_join(code_or_ip, port)


func stop() -> void:
	_rx_msgs.clear()
	is_online       = false
	is_host         = false
	is_game_started = false
	remote_peer_id  = 0
	transport       = "websocket"
	net_tick        = 0
	_roster.clear()
	_peer_to_pid.clear()
	_local_bots.clear()
	_ready_peers.clear()
	_next_pid = 2
	if multiplayer:
		if multiplayer.peer_connected.is_connected(_on_peer_connected):
			multiplayer.peer_connected.disconnect(_on_peer_connected)
		if multiplayer.peer_disconnected.is_connected(_on_peer_disconnected):
			multiplayer.peer_disconnected.disconnect(_on_peer_disconnected)
		if multiplayer.connected_to_server.is_connected(_on_connected_to_server):
			multiplayer.connected_to_server.disconnect(_on_connected_to_server)
		if multiplayer.connection_failed.is_connected(_on_connection_failed):
			multiplayer.connection_failed.disconnect(_on_connection_failed)
		if multiplayer.multiplayer_peer:
			multiplayer.multiplayer_peer.close()
			multiplayer.multiplayer_peer = null


func generate_random_room_code() -> String:
	current_room_code = "%06d" % randi_range(100000, 999999)
	return current_room_code


static func save_last_code(code: String) -> void:
	var f := FileAccess.open("user://last_room_code.txt", FileAccess.WRITE)
	if f:
		f.store_string(code)
		f.close()


static func load_last_code() -> String:
	if FileAccess.file_exists("user://last_room_code.txt"):
		var f := FileAccess.open("user://last_room_code.txt", FileAccess.READ)
		if f:
			var c := f.get_as_text().strip_edges()
			f.close()
			return c
	return ""


## Private LAN IPv4 addresses: 10.x, 172.16-31.x, 192.168.x.
static func get_private_lan_addresses() -> Array:
	var out: Array = []
	for raw in IP.get_local_addresses():
		var addr := str(raw)
		var parts := addr.split(".")
		if parts.size() != 4:
			continue
		var a := int(parts[0])
		var b := int(parts[1])
		var is_private := (a == 10) or (a == 192 and b == 168) or (a == 172 and b >= 16 and b <= 31)
		if is_private and not out.has(addr):
			out.append(addr)
	return out


func get_local_ip() -> String:
	var lans := get_private_lan_addresses()
	return str(lans[0]) if not lans.is_empty() else "127.0.0.1"


func get_room_code() -> String:
	if current_room_code != "":
		return current_room_code
	return generate_random_room_code()


func get_share_display() -> String:
	if is_enet():
		return "%s:%d" % [get_local_ip(), int(server_port)]
	return "Room %s" % get_room_code()


func get_share_link() -> String:
	if is_enet():
		return "diwall://join?host=%s:%d" % [get_local_ip(), int(server_port)]
	return "diwall://join?room=%s" % get_room_code()


static func parse_join_target(raw: String) -> String:
	var s := raw.strip_edges()
	if s.begins_with("diwall://"):
		var q_idx := s.find("?")
		if q_idx >= 0:
			var query := s.substr(q_idx + 1)
			for part in query.split("&"):
				if part.begins_with("room="):
					return part.substr(5).strip_edges()
				if part.begins_with("host="):
					return part.substr(5).strip_edges()
	return s


# ── Room Code Encoding / Decoding (unchanged) ─────────────────────────────────

static func ip_to_code(ip: String) -> String:
	var parts := ip.split(".")
	if parts.size() == 4:
		var b0 := parts[0].to_int()
		var b1 := parts[1].to_int()
		var b2 := parts[2].to_int()
		var b3 := parts[3].to_int()
		if b0 == 192 and b1 == 168:
			return "%d%03d" % [b2, b3]
		var val: int = (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
		return _int_to_base36(val)
	return ip


static func code_to_ip(code: String) -> String:
	var clean := code.strip_edges().to_upper()
	if clean in ["", "LOCAL", "LOCALHOST", "127.0.0.1", "0", "ME"]:
		return "127.0.0.1"
	if clean.contains("."):
		return clean
	if clean.is_valid_int() and clean.length() <= 6:
		var val := clean.to_int()
		var b2 := val / 1000
		var b3 := val % 1000
		var prefix := "192.168."
		for addr in IP.get_local_addresses():
			if addr.begins_with("169.254.") or addr.begins_with("127."):
				continue
			if addr.begins_with("192.168."):
				break
			elif addr.contains("."):
				var p := addr.split(".")
				prefix = "%s.%s." % [p[0], p[1]]
				break
		return "%s%d.%d" % [prefix, b2, b3]

	var int_val := _base36_to_int(clean)
	if int_val > 0:
		var b0 := (int_val >> 24) & 0xFF
		var b1 := (int_val >> 16) & 0xFF
		var b2 := (int_val >> 8) & 0xFF
		var b3 := int_val & 0xFF
		return "%d.%d.%d.%d" % [b0, b1, b2, b3]

	return "127.0.0.1"


static func _int_to_base36(val: int) -> String:
	const CHARS = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"
	if val <= 0: return "0"
	var res := ""
	while val > 0:
		res = CHARS[val % 36] + res
		val /= 36
	return res


static func _base36_to_int(code: String) -> int:
	const CHARS = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"
	var val := 0
	for i in code.length():
		var ch = code[i]
		var idx := CHARS.find(ch)
		if idx == -1: return 0
		val = val * 36 + idx
	return val


# ── Legacy 2P signals / RPCs (payload schemas unchanged) ──────────────────────

func _on_peer_connected(id: int) -> void:
	if is_host:
		var pid := allocate_pid(id)
		_assign_role_to_peer(id, pid, GameManager.selected_map)
	connected.emit()


func _on_connected_to_server() -> void:
	pass


func _on_connection_failed() -> void:
	is_online = false
	last_local_error = "Host unreachable. Check IP, port, and local firewall."
	connection_failed.emit()


func _on_peer_disconnected(id: int) -> void:
	call_deferred("_on_peer_disconnected_deferred", id)


func _on_peer_disconnected_deferred(id: int) -> void:
	if not is_online and not is_host:
		return
	if not is_host and id == 1:
		# Server/host went away: stop cleanly without tearing down bodies mid-shutdown.
		is_online = false
		last_local_error = "Host disconnected."
		_ready_peers.clear()
		peer_disconnected.emit()
		connection_failed.emit()
		return
	if remote_peer_id == id:
		remote_peer_id = 0
	_rx_msgs.erase(id)
	var pid := get_pid_for_peer(id)
	if pid != -1:
		_roster.erase(pid)
		_peer_to_pid.erase(id)
		roster_changed.emit(get_roster())
		peer_left.emit(pid, id)
	_ready_peers.erase(id)
	if is_host:
		broadcast("roster", {"roster": get_roster(), "server_pid": _local_pid,
			"map": GameManager.selected_map if GameManager else 0})
		if pid != -1:
			broadcast("peer_left", {"pid": pid, "peer_id": id})
	if not is_host and id == 1:
		peer_disconnected.emit()


@rpc("any_peer", "call_remote", "reliable")
func _rpc_assign_role(pid: int, map_id: int = 0) -> void:
	set_local_pid(pid)
	GameManager.selected_map = map_id
	var own_peer := multiplayer.get_unique_id()
	_roster.clear()
	_peer_to_pid.clear()
	_register_pid(pid, own_peer, false)
	connected.emit()
	send_to_authority("hello", {"room": current_room_code})


signal client_ready_for_sync(peer_id: int)
signal match_start_received


## Called by Main.gd on both peers after _start_game() completes building scenes.
func is_peer_ready(peer_id: int) -> bool:
	return _ready_peers.has(int(peer_id))


func notify_client_ready() -> void:
	if not is_online: return
	if is_host:
		pass
	else:
		var mp := multiplayer
		if mp == null or not mp.has_multiplayer_peer() or not (1 in mp.get_peers()):
			return
		rpc_id(1, "_rpc_client_ready")


@rpc("any_peer", "call_remote", "reliable")
func _rpc_client_ready() -> void:
	if is_host:
		_ready_peers[int(remote_peer_id)] = true
		is_game_started = true
		client_ready_for_sync.emit(remote_peer_id)
		for peer_id in multiplayer.get_peers():
			rpc_id(int(peer_id), "_rpc_start_match")


func broadcast_start_match() -> void:
	if not is_online or not is_host:
		return
	is_game_started = true
	if multiplayer and multiplayer.has_multiplayer_peer():
		for peer_id in multiplayer.get_peers():
			rpc_id(int(peer_id), "_rpc_start_match")
	send_to_clients("start_match", {})


@rpc("any_peer", "call_remote", "reliable")
func _rpc_start_match() -> void:
	is_game_started = true
	match_start_received.emit()
