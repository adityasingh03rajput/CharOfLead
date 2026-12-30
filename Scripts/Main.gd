extends Node
## Main.gd — Builds the entire Di-Wall game at runtime.
## This avoids all .tscn parsing issues by constructing the node tree in code.

const _GlueWallScript = preload("res://Scripts/GlueWall.gd")

var env_3d: Node3D
var env_2d: Node2D
var _inner_walls_3d: Node3D
var _inner_walls_2d: Node2D
var _map_editor: CanvasLayer = null
var _controls_menu: CanvasLayer = null
var _prev_mouse_mode: int = Input.MOUSE_MODE_VISIBLE
var _prev_timer_paused: bool = false
var hud: CanvasLayer

# Player references for position resets
var p1_3d: CharacterBody3D
var p2_3d: CharacterBody3D
var p1_2d: CharacterBody2D
var p2_2d: CharacterBody2D

var _hud_crosshair: ColorRect
var ai_controller: Node = null
var ai_controllers: Dictionary = {}   # pid -> AIController (authority only)

# Spawn positions
const P1_3D_SPAWN := Vector3(-8, 0.9, 8)
const P2_3D_SPAWN := Vector3(8, 0.9, -8)
const P1_2D_SPAWN := Vector2(-256, 256)   # shadow of P1_3D_SPAWN (-8, 8) at 32 px/m
const P2_2D_SPAWN := Vector2(256, -256)   # shadow of P2_3D_SPAWN (8, -8) at 32 px/m

var menu_instance: Node = null

# NetBus roster-driven player maps (pid -> body) for N-player spawning.
var _spawned_3d: Dictionary = {}
var _spawned_2d: Dictionary = {}
var _snapshot_accum: float = 0.0
# Step 1: binary delta snapshots (15 Hz, ~32 B/player max, gloo walls event-based).
const SNAP_VERSION := 1
const SNAP_INTERVAL := 1.0 / 15.0
const SNAP_FULL_EVERY := 2.0
const SNAP_INTEREST_3D := 32.0
const SNAP_INTEREST_2D := 1280.0
var _snap_seq: int = 0
var _snap_seq_recv: int = -1
var _snap_cache: Dictionary = {}       # peer_id -> {"state","is_3d","pids":{pid -> {"hp","k","t3","t2"}}}
var _snap_full_t: Dictionary = {}      # peer_id -> float seconds of last full refresh
var _snap_stats: Dictionary = {"sent": 0, "recv": 0, "bytes_sent": 0, "bytes_recv": 0}
var _gloo_cd: Dictionary = {}
var _gloo_known_ids: Dictionary = {}
var _gloo_broken_sent: Dictionary = {}
var _gloo_next_id: int = 1
var _extra_colors: Array = [Color(0.95, 0.6, 0.15), Color(0.35, 0.9, 0.45),
	Color(0.85, 0.35, 0.85), Color(0.2, 0.9, 0.9)]

# --- COL vehicle prop (Blender-made green chassis + articulated crane, Assets/Veh_GreenCrane.glb) ---
# Parked in the south-east corner of the 3D arena, parallel to the south wall.
# Solid prop: players collide with it (layer 1 = walls). Kept away from both spawn
# pads' shoulder-camera lines (P1 at (-8, 8) looks north, P2 at (8, -8) looks south)
# so weapon aim rays are never blocked from the spawn points. `--noveh` = no prop.
const VEH_SCENE_PATH := "res://Assets/Veh_GreenCrane.glb"
const VEH_SPAWN_POS := Vector3(8.6, 0.0, 9.9)
const VEH_SPAWN_YAW_DEG := 90.0

func _ready() -> void:
	# Frame cap: vsync already locks to the panel (60 Hz here), but on 120/144 Hz
	# laptops the uncapped render loop burned a full core + GPU for nothing.
	Engine.max_fps = 60
	# Default 3D render scale 0.8 (1536x864 at a 1080p window): the Forward+ scene is
	# fill-rate bound on a laptop GPU — 36% fewer pixels took the RX 6500M from
	# ~78% to ~55% GPU with no visible loss at this art style. Pass --hires for 1.0.
	if not ("--hires" in OS.get_cmdline_user_args()):
		get_viewport().scaling_3d_scale = 0.8
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	menu_instance = (load("res://Scripts/MainMenu.gd") as GDScript).new()
	add_child(menu_instance)
	menu_instance.play_requested.connect(_start_game)
	if NetworkManager and NetworkManager.has_signal("roster_changed") and not NetworkManager.roster_changed.is_connected(_on_roster_changed):
		NetworkManager.roster_changed.connect(_on_roster_changed)
	
	if "--test-visuals" in OS.get_cmdline_user_args() or "--test-visuals" in OS.get_cmdline_args():
		_run_visual_test_sequence()

	if "--aegis-smoke" in OS.get_cmdline_user_args() or "--aegis-smoke" in OS.get_cmdline_args():
		_run_aegis_smoke()

	if "--ai-probe" in OS.get_cmdline_user_args() or "--ai-probe" in OS.get_cmdline_args():
		_run_ai_probe()

	if "--probe-2d" in OS.get_cmdline_user_args() or "--probe-2d" in OS.get_cmdline_args():
		_run_2d_probe()

	if "--aero-probe" in OS.get_cmdline_user_args() or "--aero-probe" in OS.get_cmdline_args():
		_run_aero_probe()

	if "--clone-probe" in OS.get_cmdline_user_args() or "--clone-probe" in OS.get_cmdline_args():
		_run_clone_probe()

	if "--clone-ai-probe" in OS.get_cmdline_user_args() or "--clone-ai-probe" in OS.get_cmdline_args():
		_run_clone_ai_probe()

	if "--glue-probe" in OS.get_cmdline_user_args() or "--glue-probe" in OS.get_cmdline_args():
		_run_glue_probe()
	if "--glue-throw-probe" in OS.get_cmdline_user_args() or "--glue-throw-probe" in OS.get_cmdline_args():
		_run_glue_throw_probe()
	if "--glue-shot" in OS.get_cmdline_user_args() or "--glue-shot" in OS.get_cmdline_args():
		_run_glue_shot()

	if "--menu-probe" in OS.get_cmdline_user_args() or "--menu-probe" in OS.get_cmdline_args():
		_run_menu_probe()

	if "--cam-shot" in OS.get_cmdline_user_args() or "--cam-shot" in OS.get_cmdline_args():
		_run_cam_shots()

	if "--kp-probe" in OS.get_cmdline_user_args() or "--kp-probe" in OS.get_cmdline_args():
		_run_kp_probe()

	if "--cam-probe" in OS.get_cmdline_user_args() or "--cam-probe" in OS.get_cmdline_args():
		_run_cam_probe()

	if "--bench" in OS.get_cmdline_user_args() or "--bench" in OS.get_cmdline_args():
		_run_bench()

	if "--veh-probe" in OS.get_cmdline_user_args() or "--veh-probe" in OS.get_cmdline_args():
		_run_veh_probe()
	if "--nplayer-probe" in OS.get_cmdline_user_args() or "--nplayer-probe" in OS.get_cmdline_args():
		_run_nplayer_probe()
	if "--netsec-probe" in OS.get_cmdline_user_args() or "--netsec-probe" in OS.get_cmdline_args():
		_run_netsec_probe()
	if "--match-probe" in OS.get_cmdline_user_args() or "--match-probe" in OS.get_cmdline_args():
		_run_match_probe()
	if "--netstat" in OS.get_cmdline_user_args() or "--netstat" in OS.get_cmdline_args():
		_run_netstat()

	_apply_cli_network()


## CLI network flags: --server [--port=N] [--room=CODE] [--transport=websocket|enet]
##                     --client=ip:port [--room=CODE]
##                     --room=CODE (join WebSocket relay by room code)
## Probe / headless test modes never open a socket.
func _is_cli_probe_mode() -> bool:
	for a in OS.get_cmdline_user_args():
		var s := str(a)
		if s.begins_with("--"):
			var flag := s.split("=", true, 1)[0]
			if flag in ["--test-visuals", "--aegis-smoke", "--ai-probe", "--probe-2d",
				"--aero-probe", "--clone-probe", "--glue-probe", "--glue-throw-probe",
				"--glue-shot", "--menu-probe", "--cam-shot", "--kp-probe", "--cam-probe",
				"--bench", "--veh-probe", "--nplayer-probe", "--netsec-probe", "--match-probe"]:
				return true
	return false


func _apply_cli_network() -> void:
	if _is_cli_probe_mode():
		return
	var args := OS.get_cmdline_user_args()
	var room_code := ""
	var cli_transport := "enet"
	var explicit_transport := false
	var server_cmd := ""
	var client_target := ""
	var port := NetworkManager.DEFAULT_PORT
	var do_match := false
	var bot_count := 0
	var bot_pids_arg: Array = []
	for a in args:
		var s := str(a)
		if s == "--match" or s.begins_with("--match="):
			do_match = true
			if s.begins_with("--match="):
				NetworkManager.matchmaker_url = s.trim_prefix("--match=")
		elif s.begins_with("--matchmaker="):
			NetworkManager.matchmaker_url = s.trim_prefix("--matchmaker=")
		elif s == "--server" or s.begins_with("--server="):
			server_cmd = s
		elif s.begins_with("--client="):
			client_target = s.trim_prefix("--client=")
		elif s.begins_with("--room="):
			room_code = s.trim_prefix("--room=")
		elif s.begins_with("--port="):
			port = int(s.trim_prefix("--port="))
		elif s.begins_with("--transport="):
			cli_transport = s.trim_prefix("--transport=").to_lower()
			explicit_transport = true
		elif s.begins_with("--bots="):
			bot_count = clampi(int(s.trim_prefix("--bots=")), 0, 31)
		elif s.begins_with("--bot-pids="):
			for tok in s.trim_prefix("--bot-pids=").split(","):
				var bid := int(str(tok).strip_edges())
				if bid > 1 and bid <= 32:
					bot_pids_arg.append(bid)
	if do_match:
		var res := await NetworkManager.request_match({})
		if res.get("ok") != true:
			_slog("[NETCLI] match failed err='%s'" % str(res.get("error", "")))
			return
		var ticket: Dictionary = res["ticket"]
		var err := await NetworkManager.connect_with_ticket(ticket)
		_slog("[NETCLI] match mode=%s room=%s ip=%s port=%s err='%s'" % [
			str(ticket.get("mode", "")), str(ticket.get("room", "")), str(ticket.get("shard_ip", "")),
			str(ticket.get("shard_port", 0)), str(err)])
		if str(err) == "":
			call_deferred("_start_game")
		return
	if OS.has_feature("dedicated_server") and server_cmd == "" and client_target == "" and room_code == "":
		server_cmd = "--server"
		_slog("[NETCLI] dedicated_server feature auto-host")
	if client_target == "" and room_code != "" and server_cmd == "" and not explicit_transport:
		cli_transport = "websocket"
	if server_cmd != "":
		var kind := cli_transport
		if server_cmd.begins_with("--server="):
			var spec := server_cmd.trim_prefix("--server=").to_lower()
			if spec in ["websocket", "ws", "enet"]:
				kind = "websocket" if spec == "ws" else spec
		var err := NetworkManager.start_server(kind, 0, port, room_code)
		_slog("[NETCLI] server transport=%s port=%d room=%s err='%s'" % [kind, NetworkManager.server_port, NetworkManager.get_room_code(), err])
		if str(err) == "":
			if bot_pids_arg.is_empty():
				NetworkManager.set_local_bots(bot_count)
			else:
				NetworkManager.set_local_bot_pids(bot_pids_arg)
			_slog("[NETCLI] bots=%s roster=%s" % [str(GameManager.bot_pids.keys()), str(NetworkManager.get_roster().size())])
			call_deferred("_start_game")
	elif client_target != "":
		var kind := cli_transport
		var host := client_target
		if host.contains("://") or host.contains("onrender.com") or host.contains("playit.gg") or host.contains("ngrok.io"):
			kind = "websocket"
		if kind == "enet" and host.contains(":"):
			var parts := host.rsplit(":", true, 1)
			host = parts[0]
			port = int(parts[1])
		var err := NetworkManager.connect_client(kind, host, port, room_code)
		_slog("[NETCLI] client transport=%s target=%s err='%s'" % [kind, NetworkManager.get_room_code(), err])
		if not NetworkManager.match_start_received.is_connected(_cli_on_match_start):
			NetworkManager.match_start_received.connect(_cli_on_match_start)
	elif room_code != "":
		await NetworkManager.fetch_relay_token()
		var err := NetworkManager.connect_client(cli_transport, room_code, port, room_code)
		_slog("[NETCLI] join room=%s err='%s'" % [room_code, err])


## --match-probe: full client flow against a live matchmaker (guest token → ticket →
## dedicated ENet shard / P2P fallback / queue poll → reconnect token).
func _run_match_probe() -> void:
	await get_tree().create_timer(0.2).timeout
	var res := await NetworkManager.request_match({"mode": "dedicated", "allow_p2p": false})
	if res.get("ok") != true:
		_slog("[MATCH] request_failed err=%s" % str(res.get("error", "")))
		_slog("[MATCH] DONE")
		get_tree().quit()
		return
	var ticket: Dictionary = res["ticket"]
	_slog("[MATCH] ticket mode=%s room=%s ip=%s port=%s cap=%s ttl=%s" % [
		str(ticket.get("mode", "")), str(ticket.get("room", "")), str(ticket.get("shard_ip", "")),
		str(ticket.get("shard_port", 0)), str(ticket.get("capacity", 0)), str(ticket.get("ttl", 0))])
	var err := await NetworkManager.connect_with_ticket(ticket)
	_slog("[MATCH] connect err='%s' online=%s transport=%s" % [str(err), str(NetworkManager.is_online), NetworkManager.transport])
	if str(err) == "":
		_start_game()
	await get_tree().create_timer(0.5).timeout
	_slog("[MATCH] roster=%s" % str(NetworkManager.get_roster()))
	NetworkManager._mm_guest_token = ""
	var rec := await NetworkManager.request_match({"reconnect_token": str(ticket.get("reconnect_token", ""))})
	var rec_ok: bool = (rec.get("ok") == true) and (str(rec.get("ticket", {}).get("room", "")) == str(ticket.get("room", "")))
	_slog("[MATCH] reconnect=%s same_room=%s" % [str(rec.get("ok") == true), str(rec_ok)])
	await NetworkManager.cancel_match()
	_slog("[MATCH] DONE")
	get_tree().quit()


## --netstat: live 3-process ENet state snapshot (server + N clients).
## Optional: --netstat-sec=6, --netstat-hit=pid:amount (authority damage test).
func _run_netstat() -> void:
	var sec := 6.0
	var hit_pid := 0
	var hit_amt := 0.0
	var gloo_pid := 0
	var gloo_pos := Vector3.ZERO
	var do_restart := ("--netstat-restart" in OS.get_cmdline_user_args())
	var quit_after := ("--netstat-quit" in OS.get_cmdline_user_args())
	for a in OS.get_cmdline_user_args():
		var arg := str(a)
		if arg.begins_with("--netstat-sec="):
			sec = maxf(1.0, float(arg.trim_prefix("--netstat-sec=")))
		elif arg.begins_with("--netstat-hit="):
			var parts := arg.trim_prefix("--netstat-hit=").split(":")
			if parts.size() == 2:
				hit_pid = int(parts[0])
				hit_amt = float(parts[1])
		elif arg.begins_with("--netstat-gloo="):
			var parts := arg.trim_prefix("--netstat-gloo=").split(":")
			gloo_pid = int(parts[0])
			if parts.size() == 2:
				var cs := str(parts[1]).split(",")
				if cs.size() == 2:
					gloo_pos = Vector3(float(cs[0]), 0.0, float(cs[1]))
	await get_tree().create_timer(0.8).timeout
	_slog("[NETSTAT] join mode=%s pid=%d online=%s roster=%s spawned3d=%s spawned2d=%s" % [
		"server" if NetworkManager.is_server_authority() else "client",
		NetworkManager.local_pid(), str(NetworkManager.is_online),
		str(NetworkManager.get_roster().size()), str(_spawned_3d.keys()), str(_spawned_2d.keys())])
	await get_tree().create_timer(maxf(0.5, sec - 2.8)).timeout
	if hit_pid > 0 and hit_amt > 0.0 and NetworkManager.is_server_authority():
		GameManager.apply_damage(hit_pid, hit_amt, 1, "netstat")
		_slog("[NETSTAT] hit pid=%d amt=%.1f roster=%s health=%s round=%s over=%s" % [hit_pid, hit_amt, str(NetworkManager.get_roster()), str(GameManager.get_health_map()), GameManager.round_state, str(GameManager._is_over)])
	if gloo_pid > 0 and NetworkManager.is_server_authority():
		_gloo_cd[gloo_pid] = 0.0
		var gb := _node_for_pid_3d(gloo_pid)
		if gb == null:
			_slog("[NETSTAT] gloo_no_body pid=%d" % gloo_pid)
		if gb:
			var gp: Vector3 = gloo_pos if gloo_pos != Vector3.ZERO else Vector3(gb.global_position) + Vector3(0.0, 0.0, 2.6)
			var gw = _authority_spawn_gloo(gloo_pid, gp, 0.0, true, false)
			if gw:
				var wid := int(gw.get("wall_id"))
				_slog("[NETSTAT] gloo_spawn id=%d owner=%d hp=%.0f pos=%s" % [wid, gloo_pid, float(gw.get("hp")), str(gw.global_position)])
				_authority_damage_wall(wid, 60.0)
				_slog("[NETSTAT] gloo_crack id=%d hp=%.0f stage=%d" % [wid, float(gw.get("hp")), int(gw.get("_crack_stage"))])
				_authority_damage_wall(wid, 200.0)
				_slog("[NETSTAT] gloo_shatter id=%d alive=%d" % [wid, _alive_gloo_walls().size()])
	for cycle in 3:
		if cycle > 0:
			await get_tree().create_timer(2.0).timeout
		var roster := NetworkManager.get_roster()
		var pids: Array = []
		for e in roster:
			pids.append(int(e.get("pid", 0)))
		var hp: Dictionary = {}
		var pos3: Dictionary = {}
		for pid in pids:
			hp[pid] = GameManager.get_health(pid)
			var b := _node_for_pid_3d(pid)
			if b:
				pos3[pid] = [snappedf(b.global_position.x, 0.01), snappedf(b.global_position.y, 0.01), snappedf(b.global_position.z, 0.01)]
		_slog("[NETSTAT] mode=%s pid=%d online=%s round=%s over=%s roster=%s spawned3d=%s spawned2d=%s hp=%s pos3d=%s gloo=%d snap=%s" % [
			"server" if NetworkManager.is_server_authority() else "client",
			NetworkManager.local_pid(), str(NetworkManager.is_online),
			GameManager.round_state, str(GameManager._is_over), str(pids),
			str(_spawned_3d.keys()), str(_spawned_2d.keys()), str(hp), str(pos3),
			_alive_gloo_walls().size(), str(get_snapshot_stats())])
	if do_restart and NetworkManager.is_server_authority():
		GameManager.restart_match()
		_slog("[NETSTAT] restart round=%s health=%s roster=%s" % [GameManager.round_state, str(GameManager.get_health_map()), str(NetworkManager.get_roster().size())])
	if hud and hud.has_method("get_lobby_status_text"):
		_slog("[NETSTAT] lobby='%s' scoreboard=%s" % [str(hud.call("get_lobby_status_text")), str(hud.call("get_scoreboard_lines"))])
	if quit_after:
		if NetworkManager and NetworkManager.is_online:
			if not NetworkManager.is_server_authority():
				NetworkManager.send_to_authority("client_quit", {})
				await get_tree().create_timer(0.25).timeout
			NetworkManager.stop()
		get_tree().quit()


func _run_visual_test_sequence() -> void:
	await get_tree().create_timer(0.3).timeout
	_save_screenshot("screenshot_menu.png")
	await get_tree().create_timer(0.3).timeout
	_start_game()
	await get_tree().create_timer(0.5).timeout
	_save_screenshot("screenshot_state_a_3d.png")
	await get_tree().create_timer(0.5).timeout
	GameManager.is_3d_mode = false
	GameManager.mode_changed.emit(false)
	_on_mode_changed(false)
	await get_tree().create_timer(0.5).timeout
	_save_screenshot("screenshot_state_b_2d.png")
	await get_tree().create_timer(0.3).timeout
	get_tree().quit()


## --cam-probe: F1 -> Blue.  The camera must auto-follow Blue while he walks with the
## numpad (turns behind his walk direction, keeps a held key straight, heading error ~0),
## and must stop following once F1 puts it back on P1.
func _run_cam_probe() -> void:
	await get_tree().create_timer(0.2).timeout
	_start_game()
	await get_tree().create_timer(0.45).timeout
	if GameManager.timer:
		GameManager.timer.stop()
	var wt = GameManager.get("_warning_timer")
	if wt:
		wt.stop()
	var p1 = p1_3d
	var p2 = p2_3d
	var cam = env_3d.get_node_or_null("Camera3D")
	if p1 == null or p2 == null or cam == null:
		_slog("[CAM] FAIL no 3d bodies/camera")
		get_tree().quit()
		return
	var ctrl = p2.get("ai_controller")
	if ctrl:
		ctrl.set_process(false)
		ctrl.set_physics_process(false)
	p1.set_physics_process(false)
	# Open south lane: z from -12 to -4.5 is clear for every x.
	p2.call("reset_state", Vector3(0.0, 0.05, -10.5))
	p2.set("_visual_yaw", PI)
	var rig2 = p2.call("_rig")
	if rig2:
		rig2.rotation.y = PI
	cam.set("_yaw", PI)
	await get_tree().create_timer(0.2).timeout
	# F1 once: the camera switches to Blue.
	cam.call("cycle_target")
	await get_tree().create_timer(0.2).timeout
	_slog("[CAM] f1 target_is_p2=%s yaw=%.2f vis=%.2f auto=%s" % [str(cam.get("target") == p2), float(cam.call("get_yaw")), float(p2.get("_visual_yaw")), str(cam.call("is_auto_following"))])
	# 1) KP 8 (forward) 0.7 s: camera stays behind Blue, Blue walks straight.
	Input.action_press("p2_up")
	await get_tree().create_timer(0.7).timeout
	var yaw_f: float = float(cam.call("get_yaw"))
	var vis_f: float = float(p2.get("_visual_yaw"))
	var auto_f: bool = bool(cam.call("is_auto_following"))
	var p_f: Vector3 = p2.global_position
	Input.action_release("p2_up")
	_slog("[CAM] fwd auto=%s cam_vs_vis=%.2f moved=%.2f dz=%.2f" % [str(auto_f), rad_to_deg(wrapf(vis_f - yaw_f, -PI, PI)), Vector2(p_f.x, p_f.z).length(), p_f.z + 10.5])
	await get_tree().create_timer(0.35).timeout
	# 2) KP 4 (left) 1.1 s: Blue turns left of the camera and keeps a straight line while
	#    the camera swings in behind him.
	var yaw_a: float = float(cam.call("get_yaw"))
	var p_a: Vector3 = p2.global_position
	Input.action_press("p2_left")
	await get_tree().create_timer(0.5).timeout
	var p_m: Vector3 = p2.global_position
	await get_tree().create_timer(0.6).timeout
	var p_b: Vector3 = p2.global_position
	var vis_b: float = float(p2.get("_visual_yaw"))
	var yaw_b: float = float(cam.call("get_yaw"))
	var auto_b: bool = bool(cam.call("is_auto_following"))
	Input.action_release("p2_left")
	var d1: Vector3 = p_m - p_a
	var d2: Vector3 = p_b - p_m
	d1.y = 0.0
	d2.y = 0.0
	var bend: float = rad_to_deg(d1.normalized().angle_to(d2.normalized())) if (d1.length() > 0.05 and d2.length() > 0.05) else -1.0
	_slog("[CAM] left auto=%s turn=%.2f cam_vs_vis=%.2f bend_deg=%.2f dist=%.2f" % [str(auto_b), rad_to_deg(wrapf(vis_b - yaw_a, -PI, PI)), rad_to_deg(wrapf(vis_b - yaw_b, -PI, PI)), bend, p_b.distance_to(p_a)])
	await get_tree().create_timer(0.4).timeout
	# 3) KP 8 again: forward is now where the camera (behind Blue) looks.
	var yaw_c: float = float(cam.call("get_yaw"))
	var p_c: Vector3 = p2.global_position
	Input.action_press("p2_up")
	await get_tree().create_timer(0.6).timeout
	Input.action_release("p2_up")
	var mv: Vector3 = p2.global_position - p_c
	mv.y = 0.0
	var head_err: float = rad_to_deg(wrapf(atan2(-mv.x, -mv.z) - yaw_c, -PI, PI)) if mv.length() > 0.2 else 999.0
	_slog("[CAM] fwd2 dist=%.2f heading_err=%.2f" % [mv.length(), head_err])
	await get_tree().create_timer(0.3).timeout
	# 4) F1 back to P1: Blue walking must no longer steer the camera.
	cam.call("cycle_target")
	await get_tree().create_timer(0.15).timeout
	p2.call("reset_state", Vector3(0.0, 0.05, -10.5))
	p2.set("_visual_yaw", PI)
	await get_tree().create_timer(0.15).timeout
	var yaw_d: float = float(cam.call("get_yaw"))
	Input.action_press("p2_up")
	await get_tree().create_timer(0.5).timeout
	var auto_d: bool = bool(cam.call("is_auto_following"))
	Input.action_release("p2_up")
	_slog("[CAM] back_to_p1 target_is_p1=%s auto=%s dyaw=%.2f" % [str(cam.get("target") == p1), str(auto_d), wrapf(float(cam.call("get_yaw")) - yaw_d, -PI, PI)])
	_slog("[CAM] DONE")
	get_tree().quit()


## --menu-probe: the main menu must stay inside the window.  The controls legend
## used to widen the nav panel (and the START button) far past the right edge.
func _run_menu_probe() -> void:
	for i in 4:
		await get_tree().process_frame
	var vp: Vector2 = get_viewport().get_visible_rect().size
	var max_r: float = 0.0
	var max_b: float = 0.0
	var worst: String = ""
	var n_lbl: int = 0
	var n_wrap: int = 0
	var stack: Array = [menu_instance]
	while not stack.is_empty():
		var n = stack.pop_back()
		if n is Control and not (n is TextureRect) and not (n is ColorRect):
			var c := n as Control
			var right: float = c.global_position.x + c.size.x
			max_b = maxf(max_b, c.global_position.y + c.size.y)
			if right > max_r:
				max_r = right
				var ct = c.get("text")
				var cts: String = ct if ct is String else ""
				worst = "%s '%s'" % [c.get_class(), cts.substr(0, 26)]
		if n is Label:
			n_lbl += 1
			if (n as Label).autowrap_mode != TextServer.AUTOWRAP_OFF:
				n_wrap += 1
		for ch in n.get_children():
			stack.append(ch)
	_slog("[MENU] viewport=%.0fx%.0f widest_right=%.0f max_bottom=%.0f (%s) labels=%d wrapped=%d fits_x=%s fits_y=%s" % [vp.x, vp.y, max_r, max_b, worst, n_lbl, n_wrap, str(max_r <= vp.x + 1.0), str(max_b <= vp.y + 1.0)])
	_slog("[MENU] DONE")
	get_tree().quit()


func _kp_key(code: int, down: bool) -> void:
	var ev := InputEventKey.new()
	ev.keycode = code
	ev.physical_keycode = code
	ev.pressed = down
	Input.parse_input_event(ev)


func _kp_key_raw(kc: int, phys: int, down: bool) -> void:
	# Real numpad-with-NumLock-OFF event: arrow keycode + KP physical code.
	var ev := InputEventKey.new()
	ev.keycode = kc
	ev.physical_keycode = phys
	ev.pressed = down
	Input.parse_input_event(ev)


func _kp_snap(cam, p1, p2) -> Dictionary:
	var d: Dictionary = {}
	d["p2_pos"] = p2.global_position.snapped(Vector3.ONE * 0.01)
	d["p2_vel"] = p2.velocity.snapped(Vector3.ONE * 0.01)
	d["p2_yaw"] = snappedf(float(p2.get("_visual_yaw")), 0.01)
	d["p1_pos"] = p1.global_position.snapped(Vector3.ONE * 0.01)
	d["p1_yaw"] = snappedf(float(p1.get("_visual_yaw")), 0.01)
	d["p2d_pos"] = p2_2d.global_position.snapped(Vector2.ONE * 0.1)
	d["p1d_pos"] = p1_2d.global_position.snapped(Vector2.ONE * 0.1)
	d["cam_yaw"] = snappedf(float(cam.call("get_yaw")), 0.001)
	d["cam_pitch"] = snappedf(float(cam.get("_pitch")), 0.001)
	d["p2_crouch"] = bool(p2.call("_get_crouch_input"))
	d["cam_pos"] = cam.global_position.snapped(Vector3.ONE * 0.01)
	d["cam_target"] = str(cam.get("target"))
	d["cam_follow"] = bool(cam.call("is_auto_following"))
	d["ant_size"] = str(p2.get("_ant").get("size")) if p2.get("_ant") != null else "?"
	d["hp"] = [GameManager.get_health(1), GameManager.get_health(2)]
	return d


## --kp-probe: real KP 8 / 4 / 6 / 2 key events on 3D Blue with the camera on Blue (F1); logs every state change.
func _run_kp_probe() -> void:
	await get_tree().create_timer(0.2).timeout
	_start_game()
	await get_tree().create_timer(0.5).timeout
	if GameManager.timer:
		GameManager.timer.stop()
	var wt = GameManager.get("_warning_timer")
	if wt:
		wt.stop()
	var p1 = p1_3d
	var p2 = p2_3d
	var cam = env_3d.get_node_or_null("Camera3D")
	if p1 == null or p2 == null or cam == null:
		_slog("[KP] FAIL no bodies")
		get_tree().quit()
		return
	var ctrl = p2.get("ai_controller")
	if ctrl:
		ctrl.set_process(false)
		ctrl.set_physics_process(false)
	p1.set_physics_process(false)
	p2.call("reset_state", Vector3(0.0, 0.05, -10.5))
	p2.set("_visual_yaw", PI)
	var rig2 = p2.call("_rig")
	if rig2:
		rig2.rotation.y = PI
	cam.set("_yaw", PI)
	await get_tree().create_timer(0.2).timeout
	cam.call("cycle_target")
	await get_tree().create_timer(0.25).timeout
	_slog("[KP] start target=%s follow=%s" % [str(cam.get("target")), str(cam.call("is_auto_following"))])
	_slog("[KP] enum KP0=%d KP2=%d KP3=%d KP4=%d KP5=%d KP6=%d KP7=%d KP8=%d" % [KEY_KP_0, KEY_KP_2, KEY_KP_3, KEY_KP_4, KEY_KP_5, KEY_KP_6, KEY_KP_7, KEY_KP_8])
	for act in ["p2_up", "p2_down", "p2_left", "p2_right", "p2_jump", "p2_fire"]:
		var codes: Array = []
		for ev in InputMap.action_get_events(act):
			if ev is InputEventKey:
				codes.append(int((ev as InputEventKey).physical_keycode))
		_slog("[KP] action %s -> %s" % [act, str(codes)])
	var keys := [["KP8", KEY_KP_8, "p2_up", "ui_up"], ["KP4", KEY_KP_4, "p2_left", "ui_left"], ["KP6", KEY_KP_6, "p2_right", "ui_right"], ["KP5", KEY_KP_5, "p2_down", "ui_down"], ["KP2", KEY_KP_2, "p2_crouch?", "ui_down?"]]
	for kdef in keys:
		p2.call("reset_state", Vector3(0.0, 0.05, -10.5))
		p2.set("_visual_yaw", PI)
		if rig2:
			rig2.rotation.y = PI
		cam.set("_yaw", PI)
		cam.set("_pitch", -0.066)
		await get_tree().create_timer(0.45).timeout
		var a: Dictionary = _kp_snap(cam, p1, p2)
		_kp_key(int(kdef[1]), true)
		await get_tree().create_timer(0.05).timeout
		var acts: Dictionary = {}
		for act in ["p2_up", "p2_left", "p2_right", "p2_down", "ui_up", "ui_left", "ui_right", "ui_down", "p1_up", "p1_left", "p1_right", "p1_down"]:
			if Input.is_action_pressed(act):
				acts[act] = true
		await get_tree().create_timer(0.55).timeout
		var b2: Dictionary = _kp_snap(cam, p1, p2)
		_kp_key(int(kdef[1]), false)
		await get_tree().create_timer(0.35).timeout
		var changed: Array = []
		for k in a.keys():
			if str(a[k]) != str(b2[k]):
				changed.append("%s: %s -> %s" % [k, str(a[k]), str(b2[k])])
		_slog("[KP] %s (%s) actions=%s | changed: %s" % [str(kdef[0]), str(kdef[2]), str(acts.keys()), " ; ".join(changed)])
	# NumLock OFF on a real numpad (Windows): the key reports the ARROW keycode with the KP
	# physical code.  KP 2 must only crouch Blue - it must never tilt the camera.
	var arrow_keys := [["KP2_nloff", KEY_DOWN, KEY_KP_2], ["KP8_nloff", KEY_UP, KEY_KP_8], ["KP4_nloff", KEY_LEFT, KEY_KP_4], ["KP6_nloff", KEY_RIGHT, KEY_KP_6], ["ARROW_DOWN_real", KEY_DOWN, KEY_DOWN], ["ARROW_LEFT_real", KEY_LEFT, KEY_LEFT], ["ARROW_UP_real", KEY_UP, KEY_UP], ["ARROW_RIGHT_real", KEY_RIGHT, KEY_RIGHT]]
	for kd in arrow_keys:
		p2.call("reset_state", Vector3(0.0, 0.05, -10.5))
		p2.set("_visual_yaw", PI)
		if rig2:
			rig2.rotation.y = PI
		cam.set("_yaw", PI)
		cam.set("_pitch", -0.066)
		await get_tree().create_timer(0.45).timeout
		var a3: Dictionary = _kp_snap(cam, p1, p2)
		_kp_key_raw(int(kd[1]), int(kd[2]), true)
		await get_tree().create_timer(0.05).timeout
		var acts3: Dictionary = {}
		for act in ["p2_up", "p2_left", "p2_right", "p2_down", "ui_up", "ui_left", "ui_right", "ui_down"]:
			if Input.is_action_pressed(act):
				acts3[act] = true
		await get_tree().create_timer(0.65).timeout
		var b3: Dictionary = _kp_snap(cam, p1, p2)
		_kp_key_raw(int(kd[1]), int(kd[2]), false)
		await get_tree().create_timer(0.35).timeout
		var ch3: Array = []
		for k in a3.keys():
			if str(a3[k]) != str(b3[k]):
				ch3.append("%s: %s -> %s" % [k, str(a3[k]), str(b3[k])])
		_slog("[KP] %s actions=%s | changed: %s" % [str(kd[0]), str(acts3.keys()), " ; ".join(ch3)])
	_slog("[KP] DONE")
	get_tree().quit()


## --cam-shot (windowed): screenshots of the 3D camera on Red (P1) and on Blue (P2), walking.
func _run_cam_shots() -> void:
	await get_tree().create_timer(0.3).timeout
	_start_game()
	await get_tree().create_timer(0.6).timeout
	if GameManager.timer:
		GameManager.timer.stop()
	var wt = GameManager.get("_warning_timer")
	if wt:
		wt.stop()
	var p2 = p2_3d
	var cam = env_3d.get_node_or_null("Camera3D")
	if p2 == null or cam == null:
		_slog("[CSHOT] FAIL")
		get_tree().quit()
		return
	var ctrl = p2.get("ai_controller")
	if ctrl:
		ctrl.set_process(false)
		ctrl.set_physics_process(false)
	_slog("[CSHOT] start target_is_p2=%s yaw=%.2f" % [str(cam.get("target") == p2), float(cam.call("get_yaw"))])
	# 1) Red (P1) with his normal camera, holding W.
	Input.action_press("p1_up")
	await get_tree().create_timer(0.55).timeout
	await _smoke_shot("_cshot_red_fwd")
	Input.action_release("p1_up")
	await get_tree().create_timer(0.5).timeout
	# 2) Red holding D (strafe right): the camera must NOT turn.
	var yr0: float = float(cam.call("get_yaw"))
	Input.action_press("p1_right")
	await get_tree().create_timer(0.55).timeout
	await _smoke_shot("_cshot_red_right")
	Input.action_release("p1_right")
	_slog("[CSHOT] red_strafe dyaw=%.2f" % wrapf(float(cam.call("get_yaw")) - yr0, -PI, PI))
	await get_tree().create_timer(0.5).timeout
	# 3) F1 -> Blue, holding KP 8.
	cam.call("cycle_target")
	await get_tree().create_timer(0.25).timeout
	var yb0: float = float(cam.call("get_yaw"))
	Input.action_press("p2_up")
	await get_tree().create_timer(0.55).timeout
	await _smoke_shot("_cshot_blue_fwd")
	_slog("[CSHOT] blue_fwd auto=%s dyaw=%.2f" % [str(cam.call("is_auto_following")), wrapf(float(cam.call("get_yaw")) - yb0, -PI, PI)])
	await get_tree().create_timer(0.5).timeout
	await _smoke_shot("_cshot_blue_fwd2")
	Input.action_release("p2_up")
	await get_tree().create_timer(0.4).timeout
	# 4) Blue holding KP 4 (left).
	var yl0: float = float(cam.call("get_yaw"))
	Input.action_press("p2_left")
	await get_tree().create_timer(0.55).timeout
	await _smoke_shot("_cshot_blue_left")
	_slog("[CSHOT] blue_left auto=%s dyaw=%.2f" % [str(cam.call("is_auto_following")), wrapf(float(cam.call("get_yaw")) - yl0, -PI, PI)])
	Input.action_release("p2_left")
	await get_tree().create_timer(0.4).timeout
	_slog("[CSHOT] DONE")
	get_tree().quit()

func _run_glue_shot() -> void:
	await get_tree().create_timer(0.3).timeout
	_start_game()
	await get_tree().create_timer(0.7).timeout
	if GameManager.timer:
		GameManager.timer.stop()
	var wt = GameManager.get("_warning_timer")
	if wt:
		wt.stop()
	var p1 = p1_3d
	var p2 = p2_3d
	var cam = env_3d.get_node_or_null("Camera3D")
	if p1 == null or p2 == null or cam == null:
		_slog("[GSHOT] FAIL")
		get_tree().quit()
		return
	for g in get_tree().get_nodes_in_group("glue_walls_3d"):
		if is_instance_valid(g):
			g.call("shatter")
	p1.global_position = Vector3(-2.2, 0.05, -11.0)
	p2.global_position = Vector3(0.0, 0.05, -4.6)
	p1.velocity = Vector3.ZERO
	p2.velocity = Vector3.ZERO
	if cam.get("target") != p2:
		cam.call("cycle_target")
	await get_tree().create_timer(0.35).timeout
	cam.set("_yaw", 0.0)
	cam.set("_pitch", -0.22)
	await get_tree().create_timer(0.3).timeout
	p2.set("_glue_cd", 0.0)
	p2.call("_plant_glue_wall_at_cursor")
	await get_tree().create_timer(0.9).timeout
	await _smoke_shot("_glueshot_1_fresh")
	var ws: Array = get_tree().get_nodes_in_group("glue_walls_3d")
	_slog("[GSHOT] walls=%d" % ws.size())
	if ws.size() > 0:
		ws[0].call("damage_wall", 118.0)
	await get_tree().create_timer(0.5).timeout
	await _smoke_shot("_glueshot_2_cracked")
	if ws.size() > 0:
		ws[0].call("damage_wall", 160.0)
	await get_tree().create_timer(0.22).timeout
	await _smoke_shot("_glueshot_3_broken")
	_slog("[GSHOT] DONE")
	get_tree().quit()



func _run_glue_probe() -> void:
	await get_tree().create_timer(0.2).timeout
	_start_game()
	await get_tree().create_timer(0.45).timeout
	if GameManager.timer:
		GameManager.timer.stop()
	var wt = GameManager.get("_warning_timer")
	if wt:
		wt.stop()
	var p1 = p1_3d
	var p2 = p2_3d
	if p1 == null or p2 == null:
		_slog("[GLUE] FAIL no 3d bodies")
		get_tree().quit()
		return
	var ctrl = p2.get("ai_controller")
	if ctrl:
		ctrl.set_process(false)
		ctrl.set_physics_process(false)
	var cam = env_3d.get_node_or_null("Camera3D")
	for g in get_tree().get_nodes_in_group("glue_walls_3d"):
		if is_instance_valid(g):
			g.call("shatter")
	await get_tree().create_timer(0.35).timeout
	# ── 1) F5 placement: the wall pops up in FRONT of Blue along the camera's look dir ──
	p1.global_position = Vector3(0.0, 0.05, -11.0)
	p2.global_position = Vector3(0.0, 0.05, -5.5)
	p1.velocity = Vector3.ZERO
	p2.velocity = Vector3.ZERO
	if cam and cam.get("target") != p2:
		cam.call("cycle_target")
	await get_tree().create_timer(0.3).timeout
	if cam:
		cam.set("_yaw", 0.0)
		cam.set("_pitch", -0.12)
	await get_tree().create_timer(0.2).timeout
	var want: Vector3 = p2.global_position + Vector3(0.0, 0.0, -3.2)
	if cam:
		var cf: Vector3 = -cam.global_transform.basis.z
		var fd := Vector3(cf.x, 0.0, cf.z)
		if fd.length_squared() > 0.0001:
			want = p2.global_position + fd.normalized() * 3.2
	p2.set("_glue_cd", 0.0)
	p2.call("_plant_glue_wall_at_cursor")
	await get_tree().create_timer(0.35).timeout
	var walls: Array = get_tree().get_nodes_in_group("glue_walls_3d")
	if walls.is_empty():
		_slog("[GLUE] front_place walls=0 -> FAIL")
		_slog("[GLUE] DONE fail")
		get_tree().quit()
		return
	var wall = walls[0]
	_slog("[GLUE] front_place walls=%d p2=%s wall=%s want=%s err=%.2f" % [walls.size(), str(p2.global_position.snapped(Vector3.ONE * 0.01)), str((wall as Node3D).global_position.snapped(Vector3.ONE * 0.01)), str(want.snapped(Vector3.ONE * 0.01)), (wall as Node3D).global_position.distance_to(want)])
	_slog("[GLUE] wall hp=%.0f life=%.1f" % [float(wall.get("hp")), float(wall.get("life"))])
	# ── 2) cover blocks Iron Man's ray; shooting the wall chips durability, never Blue ──
	var wpn = p1.get("_weapon")
	var from: Vector3 = p1.global_position + Vector3(0.0, 1.2, 0.0)
	var to: Vector3 = p2.global_position + Vector3(0.0, 1.0, 0.0)
	var res: Dictionary = wpn.call("_ray", from, to)
	var col = res.get("collider")
	_slog("[GLUE] ray_blocked=%s is_wall_body=%s" % [str(not res.is_empty()), str(col == wall.get("body"))])
	var hp0: float = float(wall.get("hp"))
	var blue0: float = float(GameManager.get_health(2))
	var hit_ok: bool = bool(wpn.call("_try_damage", res, 80.0, "pulse"))
	var hp1: float = float(wall.get("hp"))
	var blue1: float = float(GameManager.get_health(2))
	_slog("[GLUE] shot_on_wall landed=%s hp %.0f->%.0f (expect -60) blue_hp %.0f->%.0f (must not change)" % [str(hit_ok), hp0, hp1, blue0, blue1])
	var st_after_shot: int = int(wall.get("_crack_stage"))
	wall.call("damage_wall", 70.0)
	var st2: int = int(wall.get("_crack_stage"))
	wall.call("damage_wall", 60.0)
	var st3: int = int(wall.get("_crack_stage"))
	var crk: Array = wall.get("_cracks")
	var shown: int = 0
	for c in crk:
		if c is Node3D and (c as Node3D).visible:
			shown += 1
	_slog("[GLUE] cracks stages %d -> %d -> %d (hp=%.0f) crack_lines_visible=%d" % [st_after_shot, st2, st3, float(wall.get("hp")), shown])
	# ── 3) durability gone -> shatters, shots pass through again ──
	wall.call("damage_wall", 50.0)
	await get_tree().create_timer(0.45).timeout
	var res2: Dictionary = wpn.call("_ray", from, to)
	var col2 = res2.get("collider")
	_slog("[GLUE] broken=%s walls=%d ray_free=%s col2=%s" % [str(not is_instance_valid(wall)), get_tree().get_nodes_in_group("glue_walls_3d").size(), str(col2 == p2), str(col2)])
	# ── 4) glue twist: an enemy touching the gel is slowed ──
	p2.set("_glue_cd", 0.0)
	p2.call("plant_glue_wall_at", Vector3(0.0, 0.0, -8.2))
	await get_tree().create_timer(0.3).timeout
	var w2: Array = get_tree().get_nodes_in_group("glue_walls_3d")
	var oldest = w2[0] if w2.size() > 0 else null
	var oldest_was_valid: bool = oldest != null and is_instance_valid(oldest)
	p1.global_position = Vector3(0.0, 0.05, -8.2)
	p1.velocity = Vector3.ZERO
	await get_tree().create_timer(0.25).timeout
	_slog("[GLUE] glued_p1 glue_t=%.2f" % float(p1.get("glue_t")))
	p1.global_position = P1_3D_SPAWN
	await get_tree().create_timer(0.1).timeout
	# ── 5) Free Fire cap: 3 walls alive, the 4th shatters the oldest ──
	for i in 3:
		p2.set("_glue_cd", 0.0)
		p2.call("plant_glue_wall_at", Vector3(-2.0 + float(i) * 2.0, 0.0, -8.2))
		await get_tree().create_timer(0.08).timeout
	await get_tree().create_timer(0.45).timeout
	var alive: Array = get_tree().get_nodes_in_group("glue_walls_3d")
	var alive_info: Array = []
	for aw in alive:
		alive_info.append("%s@%s hp=%.0f born=%d" % [str(aw.name), str((aw as Node3D).global_position.snapped(Vector3.ONE * 0.1)), float(aw.get("hp")), int(aw.get("born"))])
	_slog("[GLUE] cap_after_4_plants alive=%d (cap 3) oldest_gone=%s (was_live=%s)" % [alive.size(), str(oldest_was_valid and not is_instance_valid(oldest)), str(oldest_was_valid)])
	_slog("[GLUE] alive: %s" % " | ".join(alive_info))
	# ── 6) natural melt ──
	var melting = alive[0] if alive.size() > 0 else null
	if melting != null:
		melting.set("life", 0.35)
	await get_tree().create_timer(1.0).timeout
	_slog("[GLUE] expired=%s" % str(melting == null or not is_instance_valid(melting)))
	_slog("[GLUE] DONE")
	get_tree().quit()


## --clone-probe: P2's idle clones are decoys - a weapon hit pops the clone
## and never leaks into Blue's HP, and the AI must not plant a double as a
## reaction to being attacked.
func _clone_count_p2(p2: Node) -> int:
	var n := 0
	for c in get_tree().get_nodes_in_group("p2_body_3d"):
		if c != p2 and is_instance_valid(c) and bool(c.get("is_idle_clone")):
			n += 1
	return n


func _run_clone_probe() -> void:
	await get_tree().create_timer(0.2).timeout
	_start_game()
	await get_tree().create_timer(0.45).timeout
	if GameManager.timer:
		GameManager.timer.stop()
	var wt = GameManager.get("_warning_timer")
	if wt:
		wt.stop()
	var p1 = p1_3d
	var p2 = p2_3d
	if p1 == null or p2 == null:
		_slog("[CLONE] FAIL no 3d bodies")
		get_tree().quit()
		return
	var ctrl = p2.get("ai_controller")
	if ctrl:
		ctrl.set_process(false)
	var sh = p2.get("_shield")
	if sh and is_instance_valid(sh):
		sh.set_process(false)
		sh.set_physics_process(false)
	sh.set("field_t", 0.0)
	sh.set("guard_held", false)
	sh.set("invuln", 0.0)
	GameManager._health[2] = 100.0
	p2.set("_implant_cd", 0.0)
	p2.call("_implant_clone", Vector3(p2.global_position.x + 3.5, 0.9, p2.global_position.z))
	_freeze_clone_ai(p2)
	await get_tree().create_timer(0.2).timeout
	var clone = null
	for c in get_tree().get_nodes_in_group("p2_body_3d"):
		if c != p2 and bool(c.get("is_idle_clone")):
			clone = c
	if clone == null:
		_slog("[CLONE] FAIL no clone planted")
		get_tree().quit()
		return
	var wpn = p1.get("_weapon")
	var hit := {"collider": clone, "position": clone.global_position + Vector3(0.0, 1.0, 0.0), "normal": Vector3.UP}
	var landed: bool = bool(wpn.call("_try_damage", hit, 35.0, "probe"))
	await get_tree().create_timer(0.15).timeout
	_slog("[CLONE] ray_on_clone landed=%s clone_gone=%s hp=%.1f" % [str(landed), str(not is_instance_valid(clone)), GameManager.get_health(2)])
	p2.set("_implant_cd", 0.0)
	p2.call("_implant_clone", Vector3(p2.global_position.x + 3.5, 0.9, p2.global_position.z))
	_freeze_clone_ai(p2)
	await get_tree().create_timer(0.2).timeout
	var clone2 = null
	for c in get_tree().get_nodes_in_group("p2_body_3d"):
		if c != p2 and bool(c.get("is_idle_clone")):
			clone2 = c
	var hp_pre: float = GameManager.get_health(2)
	var aoe_clone: bool = bool(wpn.call("_proximity_sphere", clone2.global_position + Vector3(0.0, 1.0, 0.0), 1.6, 30.0, "probe"))
	_slog("[CLONE] aoe_on_clone hit=%s hp=%.1f" % [str(aoe_clone), GameManager.get_health(2)])
	var aoe_real: bool = bool(wpn.call("_proximity_sphere", p2.global_position + Vector3(0.0, 1.0, 0.0), 1.6, 30.0, "probe"))
	_slog("[CLONE] aoe_on_real hit=%s hp=%.1f (pre=%.1f)" % [str(aoe_real), GameManager.get_health(2), hp_pre])
	if ctrl:
		ctrl.set("_clone_timer", 0.0)
		ctrl.set("_virt_clone_pos", null)
		ctrl.set("_hurt_timer", 2.5)
		ctrl.call("_maybe_plant_clone_3d", p2.global_position + Vector3(2.5, 0.0, 0.0))
		var blocked: bool = ctrl.get("_virt_clone_pos") == null
		ctrl.set("_hurt_timer", 0.0)
		ctrl.set("_clone_timer", 0.0)
		var los: bool = bool(ctrl.call("_has_line_of_sight_3d"))
		ctrl.call("_maybe_plant_clone_3d", p2.global_position + Vector3(2.5, 0.0, 0.0))
		_slog("[CLONE] ai_hurt_blocked=%s los=%s seen_planted=%s" % [str(blocked), str(los), str(ctrl.get("_virt_clone_pos") != null)])
	# Input gate: P1's LMB fire must never plant for Blue; P2's KP 1 must.
	for c in get_tree().get_nodes_in_group("p2_body_3d"):
		if c != p2 and is_instance_valid(c) and bool(c.get("is_idle_clone")):
			c.call("_dispel_clone")
	await get_tree().create_timer(0.25).timeout
	p2.set("_implant_cd", 0.0)
	var n0: int = _clone_count_p2(p2)
	var ev_lmb := InputEventMouseButton.new()
	ev_lmb.button_index = MOUSE_BUTTON_LEFT
	ev_lmb.pressed = true
	Input.parse_input_event(ev_lmb)
	await get_tree().create_timer(0.3).timeout
	var n1: int = _clone_count_p2(p2)
	ev_lmb = InputEventMouseButton.new()
	ev_lmb.button_index = MOUSE_BUTTON_LEFT
	ev_lmb.pressed = false
	Input.parse_input_event(ev_lmb)
	var ev_kp := InputEventKey.new()
	ev_kp.keycode = KEY_KP_1
	ev_kp.physical_keycode = KEY_KP_1
	ev_kp.pressed = true
	Input.parse_input_event(ev_kp)
	await get_tree().create_timer(0.3).timeout
	var n2: int = _clone_count_p2(p2)
	ev_kp = InputEventKey.new()
	ev_kp.keycode = KEY_KP_1
	ev_kp.physical_keycode = KEY_KP_1
	ev_kp.pressed = false
	Input.parse_input_event(ev_kp)
	_slog("[CLONE] input_gate lmb_planted=%d kp1_planted=%d cam=%s" % [n1 - n0, n2 - n1, str(get_viewport().get_camera_3d() != null)])
	_slog("[CLONE] DONE")
	get_tree().quit()


func _freeze_clone_ai(p2: Node) -> void:
	for c in get_tree().get_nodes_in_group("p2_body_3d"):
		if c != p2 and is_instance_valid(c) and bool(c.get("is_idle_clone")):
			var cai = c.get("ai_controller")
			if cai != null and is_instance_valid(cai):
				cai.set_process(false)


## --clone-ai-probe: verifies Blue's decoy clones carry their own defensive AI
## (movement / cover / Aegis shield / glue wall) without planting more clones,
## hurting either player, or leaking their brain into a body-hop.
func _run_clone_ai_probe() -> void:
	await get_tree().create_timer(0.2).timeout
	_start_game()
	await get_tree().create_timer(0.45).timeout
	if GameManager.timer:
		GameManager.timer.stop()
	var wt = GameManager.get("_warning_timer")
	if wt:
		wt.stop()
	var p1 = p1_3d
	var p2 = p2_3d
	if p1 == null or p2 == null:
		_slog("[CLONAI] FAIL no 3d bodies")
		get_tree().quit()
		return
	var ctrl = p2.get("ai_controller")
	if ctrl:
		ctrl.set_process(false)
	var sh = p2.get("_shield")
	if sh and is_instance_valid(sh):
		sh.set_process(false)
		sh.set_physics_process(false)
	GameManager._health[1] = 100.0
	GameManager._health[2] = 100.0
	p1.global_position = p2.global_position + Vector3(-3.5, 0.0, 0.0)
	p2.set("_implant_cd", 0.0)
	p2.call("_implant_clone", p2.global_position + Vector3(0.0, 0.0, 3.0))
	await get_tree().create_timer(0.15).timeout
	var clone = null
	for c in get_tree().get_nodes_in_group("p2_body_3d"):
		if c != p2 and is_instance_valid(c) and bool(c.get("is_idle_clone")):
			clone = c
			break
	if clone == null:
		_slog("[CLONAI] FAIL no clone planted")
		get_tree().quit()
		return
	var cai = clone.get("ai_controller")
	var csh = clone.get("_shield")
	var los: bool = bool(cai.call("_clone_los")) if cai != null else false
	var p0: Vector3 = clone.global_position
	var n0: int = _clone_count_p2(p2)
	await get_tree().create_timer(1.4).timeout
	var moved: float = p0.distance_to(clone.global_position)
	var field: bool = csh != null and (float(csh.get("field_t")) > 0.0 or float(csh.get("field_cd")) > 0.0)
	var spawned: int = _clone_count_p2(p2) - n0
	_slog("[CLONAI] brain=%s los=%s moved=%.2f shield=%s new_clones=%d hp1=%.1f hp2=%.1f" % [
		str(cai != null), str(los), moved, str(field), spawned, GameManager.get_health(1), GameManager.get_health(2)])
	# Force a close-range encounter to verify the clone's defensive Glue Wall channel.
	p1.global_position = clone.global_position + (Vector3.ZERO - clone.global_position).normalized() * 3.0
	cai.set("_clone_glue_cd", 0.0)
	cai.call("reset_shared_cd")
	var walls0: int = get_tree().get_nodes_in_group("glue_walls_3d").size()
	await get_tree().create_timer(0.5).timeout
	var walls1: int = get_tree().get_nodes_in_group("glue_walls_3d").size()
	_slog("[CLONAI] glue_walls %d->%d dist=%.2f los=%s gcd=%.2f" % [
		walls0, walls1, p1.global_position.distance_to(clone.global_position),
		str(bool(cai.call("_clone_los"))), float(clone.get("_glue_cd"))])
	clone.call("retire_clone_ai")
	var retired: bool = cai == null or not is_instance_valid(cai) or cai.is_queued_for_deletion()
	_slog("[CLONAI] retired=%s body_ai=%s" % [str(retired), str(clone.get("ai_controller") == null)])
	get_tree().quit()


## --aero-probe: regression probe for the AEGIS air maneuvers (P1 / Iron Man).
## Drives the physical keys (V flip, D+V corkscrew, U loop, Z reversal, B dash, Alt drift)
## and logs mode / velocity / rig pose / camera yaw so the port stays honest.
func _aero_key(code: int, down: bool) -> void:
	var ev := InputEventKey.new()
	ev.keycode = code
	ev.physical_keycode = code
	ev.pressed = down
	Input.parse_input_event(ev)


func _run_aero_probe() -> void:
	await get_tree().create_timer(0.2).timeout
	_start_game()
	await get_tree().create_timer(0.45).timeout
	if GameManager.timer:
		GameManager.timer.stop()
	var wt = GameManager.get("_warning_timer")
	if wt:
		wt.stop()
	if p2_3d:
		p2_3d.set_physics_process(false)
	var p1 = p1_3d
	var cam = env_3d.get_node_or_null("Camera3D")
	p1.call("reset_state", P1_3D_SPAWN)
	p1.global_position = Vector3(P1_3D_SPAWN.x, 14.0, P1_3D_SPAWN.z)
	p1.call("_set_flying", true, false)
	await get_tree().create_timer(0.3).timeout
	var rig = p1.call("_rig")
	# 1) V — front flip
	_aero_key(KEY_V, true)
	await get_tree().create_timer(0.08).timeout
	_aero_key(KEY_V, false)
	await get_tree().create_timer(0.28).timeout
	_slog("[AERO] flip mode=%s pitch=%.2f roll=%.2f vy=%.2f rig_x=%.2f rig_z=%.2f" % [str(p1.get("_mv_mode")), float(p1.get("_mv_pitch")), float(p1.get("_mv_roll")), p1.velocity.y, (rig.rotation.x if rig else 0.0), (rig.rotation.z if rig else 0.0)])
	await get_tree().create_timer(0.75).timeout
	_slog("[AERO] flip_end mode=%s pitch=%.2f rig_x=%.2f" % [str(p1.get("_mv_mode")), float(p1.get("_mv_pitch")), (rig.rotation.x if rig else 0.0)])
	# 2) D + V — corkscrew
	var cx0: float = p1.global_position.x
	var cy0: float = p1.global_position.y
	_aero_key(KEY_D, true)
	await get_tree().create_timer(0.06).timeout
	_aero_key(KEY_V, true)
	await get_tree().create_timer(0.08).timeout
	_aero_key(KEY_V, false)
	await get_tree().create_timer(0.42).timeout
	_slog("[AERO] cork mode=%s roll=%.2f roll_rig=%.2f roll_s=%.2f dx=%.2f dy=%.2f v=%.2f" % [str(p1.get("_mv_mode")), float(p1.get("_mv_roll")), (rig.rotation.z if rig else 0.0), float(p1.get("_roll_z")), p1.global_position.x - cx0, p1.global_position.y - cy0, p1.velocity.length()])
	await get_tree().create_timer(0.6).timeout
	_aero_key(KEY_D, false)
	_slog("[AERO] cork_end mode=%s dx=%.2f" % [str(p1.get("_mv_mode")), p1.global_position.x - cx0])
	# 3) U — vertical loop
	await get_tree().create_timer(0.3).timeout
	var ly0: float = p1.global_position.y
	_aero_key(KEY_U, true)
	await get_tree().create_timer(0.08).timeout
	_aero_key(KEY_U, false)
	await get_tree().create_timer(1.14).timeout
	_slog("[AERO] loop apex mode=%s dy=%.2f radius=%.2f rig_x=%.2f roll_s=%.2f rig_z=%.2f" % [str(p1.get("_mv_mode")), p1.global_position.y - ly0, float(p1.get("_mv_radius")), (rig.rotation.x if rig else 0.0), float(p1.get("_roll_z")), (rig.rotation.z if rig else 0.0)])
	await get_tree().create_timer(1.45).timeout
	_slog("[AERO] loop_end mode=%s dy=%.2f rig_x=%.2f rig_z=%.2f roll=%.2f" % [str(p1.get("_mv_mode")), p1.global_position.y - ly0, (rig.rotation.x if rig else 0.0), (rig.rotation.z if rig else 0.0), float(p1.get("_mv_roll"))])
	# 4) Z — reversal (camera + suit swing 180°)
	var yaw0: float = float(cam.call("get_yaw")) if cam else 0.0
	var vyaw0: float = float(p1.get("_visual_yaw"))
	_aero_key(KEY_Z, true)
	await get_tree().create_timer(0.08).timeout
	_aero_key(KEY_Z, false)
	await get_tree().create_timer(0.2).timeout
	_slog("[AERO] rev_mid mode=%s pitch=%.2f" % [str(p1.get("_mv_mode")), float(p1.get("_mv_pitch"))])
	await get_tree().create_timer(0.62).timeout
	_slog("[AERO] rev_end mode=%s dyaw=%.2f dvis=%.2f delay=%.2f" % [str(p1.get("_mv_mode")), wrapf((float(cam.call("get_yaw")) if cam else 0.0) - yaw0, -PI, PI), wrapf(float(p1.get("_visual_yaw")) - vyaw0, -PI, PI), float(p1.get("_mv_delay"))])
	# 5) B — air dash (blocked during the reversal lockout, then fires)
	await get_tree().create_timer(0.5).timeout
	var dp0: Vector3 = p1.global_position
	_aero_key(KEY_B, true)
	await get_tree().create_timer(0.08).timeout
	_aero_key(KEY_B, false)
	await get_tree().create_timer(0.14).timeout
	_slog("[AERO] dash mode=%s speed=%.2f" % [str(p1.get("_mv_mode")), p1.velocity.length()])
	await get_tree().create_timer(0.5).timeout
	_slog("[AERO] dash_end mode=%s dist=%.2f delay=%.2f" % [str(p1.get("_mv_mode")), p1.global_position.distance_to(dp0), float(p1.get("_mv_delay"))])
	# 6) Alt (hold) — drift air brake
	await get_tree().create_timer(0.6).timeout
	var sp0: float = Vector2(p1.velocity.x, p1.velocity.z).length()
	_aero_key(KEY_ALT, true)
	await get_tree().create_timer(0.7).timeout
	_slog("[AERO] drift drift=%.2f speed=%.2f (from %.2f) rig_x=%.2f rig_z=%.2f" % [float(p1.get("_mv_drift")), Vector2(p1.velocity.x, p1.velocity.z).length(), sp0, (rig.rotation.x if rig else 0.0), (rig.rotation.z if rig else 0.0)])
	_aero_key(KEY_ALT, false)
	await get_tree().create_timer(0.4).timeout
	_slog("[AERO] drift_end drift=%.2f" % [float(p1.get("_mv_drift"))])
	# 7) V on foot → launches into flight
	p1.call("_set_flying", false)
	p1.global_position = Vector3(P1_3D_SPAWN.x, 0.95, P1_3D_SPAWN.z)
	p1.velocity = Vector3.ZERO
	await get_tree().create_timer(0.6).timeout
	_slog("[AERO] on_foot flying=%s on_floor=%s" % [str(p1.call("is_flying")), str(p1.is_on_floor())])
	_aero_key(KEY_V, true)
	await get_tree().create_timer(0.08).timeout
	_aero_key(KEY_V, false)
	await get_tree().create_timer(0.22).timeout
	_slog("[AERO] ground_flip flying=%s mode=%s y=%.2f vy=%.2f" % [str(p1.call("is_flying")), str(p1.get("_mv_mode")), p1.global_position.y, p1.velocity.y])
	await get_tree().create_timer(0.9).timeout
	_slog("[AERO] DONE")
	_dump_smoke()
	get_tree().quit()


func _run_aegis_smoke() -> void:
	await get_tree().create_timer(0.2).timeout
	_start_game()
	await get_tree().create_timer(0.4).timeout
	# Keep the arena in State A (3D) for the whole test: the automatic
	# dimension-swap timer would otherwise fire mid-run and flip the view to 2D.
	if GameManager.timer:
		GameManager.timer.stop()
	var wt = GameManager.get("_warning_timer")
	if wt:
		wt.stop()
	var cam = env_3d.get_node_or_null("Camera3D")
	_slog(str("[SMOKE] cam=") + str(cam != null) + str(" script=") + str((cam.get_script().resource_path if cam and cam.get_script() else "none")))
	_slog(str("[SMOKE] cam_target=") + str((cam.get("target") if cam else null)) + str(" fov=") + str((cam.fov if cam else 0.0)) + str(" pos=") + str((cam.global_position if cam else Vector3.ZERO)))
	_slog(str("[SMOKE] p1=") + str(p1_3d) + str(" iron=") + str((p1_3d.get("_is_iron_man") if p1_3d else null)) + str(" suit=") + str((p1_3d.get("_suit") if p1_3d else null)))
	_slog(str("[SMOKE] p2_iron=") + str((p2_3d.get("_is_iron_man") if p2_3d else null)))
	var p2_suit = p2_3d.get("_suit") if p2_3d else null
	_slog(str("[SMOKE] p2_suit=") + str(p2_suit) + str(" palette=") + str((p2_suit.get("palette") if p2_suit else -1)) + str(" armor=") + str((p2_suit.get("mat_red").albedo_color if p2_suit and p2_suit.get("mat_red") else Color.BLACK)))
	if DisplayServer.get_name() != "headless" and cam:
		await get_tree().create_timer(0.4).timeout
		await _smoke_shot("aegis_smoke_1_ground")
		cam.set("_yaw", PI + 0.38)
		cam.set("_pitch", -0.06)
		await get_tree().create_timer(0.5).timeout
		await _smoke_shot("aegis_smoke_2_front")
		cam.set("_yaw", 0.0)
		cam.set("_pitch", -0.22)
		await get_tree().create_timer(0.4).timeout
	if p1_3d and p1_3d.has_method("aegis_flight_state"):
		var st0: Dictionary = p1_3d.call("aegis_flight_state")
		_slog(str("[SMOKE] state0=") + str(st0))
		p1_3d.call("_set_flying", true, true)
		await get_tree().create_timer(0.7).timeout
		if DisplayServer.get_name() != "headless" and cam:
			await _smoke_shot("aegis_smoke_3_flight")
			cam.set("_yaw", PI - 0.45)
			cam.set("_pitch", -0.12)
			await get_tree().create_timer(0.45).timeout
			await _smoke_shot("aegis_smoke_4_flight_front")
		var st1: Dictionary = p1_3d.call("aegis_flight_state")
		_slog(str("[SMOKE] after_launch pos=") + str(p1_3d.global_position) + str(" state=") + str(st1))
		_slog(str("[SMOKE] cam_air pos=") + str((cam.global_position if cam else Vector3.ZERO)) + str(" fov=") + str((cam.fov if cam else 0.0)) + str(" rot=") + str((cam.rotation if cam else Vector3.ZERO)))
		var rig = p1_3d.get("_skeleton").get("rig") if p1_3d.get("_skeleton") else null
		if rig:
			var joints: Dictionary = p1_3d.get("_skeleton").get("joints")
			_slog(str("[SMOKE] rig_children=") + str(rig.get_child_count()) + str(" joints=") + str(joints.size()) + str(" visible=") + str(rig.visible))
	# ── Shooting / recoil / P2 clone-plant regression ────────────────────────
	if p1_3d and p2_3d and cam:
		p1_3d.call("reset_state", P1_3D_SPAWN)
		p2_3d.call("reset_state", P2_3D_SPAWN)
		p2_3d.global_position = Vector3(P1_3D_SPAWN.x, 0.9, P1_3D_SPAWN.z - 4.0)
		p2_3d.velocity = Vector3.ZERO
		await get_tree().create_timer(0.3).timeout
		# Converge the camera forward (crosshair) onto Blue's chest.
		var chest: Vector3 = p2_3d.global_position + Vector3.UP * 1.1
		for _k in range(5):
			var cpos: Vector3 = cam.global_position
			var dvec: Vector3 = chest - cpos
			cam.set("_yaw", atan2(-dvec.x, -dvec.z))
			cam.set("_pitch", clampf(atan2(dvec.y, Vector2(dvec.x, dvec.z).length()), -1.43, 1.43))
			await get_tree().create_timer(0.2).timeout
		var cpos2: Vector3 = cam.global_position
		var fwd_err: float = rad_to_deg((-cam.global_transform.basis.z).angle_to((chest - cpos2).normalized()))
		_slog(str("[SMOKE] aim_err_deg=") + str(fwd_err) + str(" cam_yaw=") + str(cam.call("get_yaw")) + str(" pitch=") + str(cam.get("_pitch")) + str(" cam_pos=") + str(cpos2))
		var wpn = p1_3d.get("_weapon")
		if wpn:
			for w in [0, 1]:
				GameManager._health[2] = 100.0
				GameManager.health_changed.emit(2, 100.0, GameManager.max_health)
				wpn.call("set_weapon", w)
				await get_tree().create_timer(0.4).timeout
				var rot_before: float = cam.rotation.x
				wpn.call("try_fire")
				await get_tree().create_timer(0.05).timeout
				_slog(str("[SMOKE] shoot wpn=") + str(w) + str(" rot_x=") + str(rot_before) + str("->") + str(cam.rotation.x) + str(" recoil=") + str(cam.get("_recoil")) + str(" pitch=") + str(cam.get("_pitch")) + str(" hp2=") + str(GameManager.get_health(2)))
			await get_tree().create_timer(0.9).timeout
			_slog(str("[SMOKE] recoil_settled=") + str(cam.get("_recoil")) + str(" rot_x=") + str(cam.rotation.x) + str(" pitch=") + str(cam.get("_pitch")))
			wpn.call("do_melee", p1_3d.call("_rig"))
			await get_tree().create_timer(0.3).timeout
			_slog(str("[SMOKE] melee_ok hp2=") + str(GameManager.get_health(2)))
			GameManager._health[2] = 100.0
			GameManager.health_changed.emit(2, 100.0, GameManager.max_health)
		# ── AEGIS attacking arsenal (P1) + shield kit (P2) — every weapon ────
		var wpn2 = p1_3d.get("_weapon")
		var shd = p2_3d.get("_shield")
		if wpn2:
			_slog(str("[SMOKE] arsenal=") + str((wpn2.get_script().resource_path if wpn2.get_script() else "none")) + str(" set_controls=") + str(wpn2.has_method("set_controls")) + str(" shield=") + str(shd != null) + str(" shield_group=") + str(get_tree().get_nodes_in_group("aegis_shield_3d").size()))
			# Drive the arsenal directly (bypass Player3D's live mouse/keyboard polling).
			wpn2.set("manual_controls", true)
			p1_3d.call("reset_state", P1_3D_SPAWN)
			p2_3d.call("reset_state", P2_3D_SPAWN)
			p2_3d.global_position = Vector3(P1_3D_SPAWN.x, 0.9, P1_3D_SPAWN.z - 3.0)
			p2_3d.velocity = Vector3.ZERO
			await get_tree().create_timer(0.3).timeout
			for _k in range(5):
				var cp2: Vector3 = cam.global_position
				var dv2: Vector3 = (p2_3d.global_position + Vector3.UP * 1.1) - cp2
				cam.set("_yaw", atan2(-dv2.x, -dv2.z))
				cam.set("_pitch", clampf(atan2(dv2.y, Vector2(dv2.x, dv2.z).length()), -1.43, 1.43))
				await get_tree().create_timer(0.18).timeout
			# 1) Palm Repulsor (LMB hold)
			GameManager._health[2] = 100.0
			wpn2.call("clear_all")
			wpn2.call("set_controls", true, false, false, "")
			await get_tree().create_timer(0.26).timeout
			wpn2.call("clear_controls")
			var d_pulse: float = 100.0 - GameManager.get_health(2)
			# 2) Twin Repulsor Beam (RMB hold)
			GameManager._health[2] = 100.0
			wpn2.call("clear_all")
			wpn2.call("set_controls", false, true, false, "")
			await get_tree().create_timer(0.4).timeout
			wpn2.call("clear_controls")
			var d_beam: float = 100.0 - GameManager.get_health(2)
			# 3) Core Burst (1)
			GameManager._health[2] = 100.0
			wpn2.call("clear_all")
			wpn2.call("_try_special", "chest", "CORE BURST")
			await get_tree().create_timer(1.25).timeout
			var d_chest: float = 100.0 - GameManager.get_health(2)
			# 4) Shoulder Salvo (2)
			GameManager._health[2] = 100.0
			wpn2.call("clear_all")
			wpn2.call("_try_special", "salvo", "SHOULDER SALVO")
			await get_tree().create_timer(2.3).timeout
			var d_salvo: float = 100.0 - GameManager.get_health(2)
			# 5) Fire Jets (3 hold)
			GameManager._health[2] = 100.0
			wpn2.call("clear_all")
			wpn2.call("set_controls", false, false, true, "")
			await get_tree().create_timer(0.42).timeout
			wpn2.call("clear_controls")
			await get_tree().create_timer(0.1).timeout
			var d_flame: float = 100.0 - GameManager.get_health(2)
			# 6) Solar Sweep (4)
			GameManager._health[2] = 100.0
			wpn2.call("clear_all")
			wpn2.call("_try_special", "sweep", "SOLAR SWEEP")
			await get_tree().create_timer(1.75).timeout
			var d_sweep: float = 100.0 - GameManager.get_health(2)
			# 7) Shock Wave (Q)
			GameManager._health[2] = 100.0
			wpn2.call("clear_all")
			wpn2.call("set_controls", false, false, false, "shock")
			await get_tree().create_timer(0.12).timeout
			var d_shock: float = 100.0 - GameManager.get_health(2)
			# 8) Fracture (X)
			GameManager._health[2] = 100.0
			wpn2.call("clear_all")
			wpn2.call("_try_special", "fracture", "FRACTURE")
			await get_tree().create_timer(0.8).timeout
			var d_fract: float = 100.0 - GameManager.get_health(2)
			_slog(str("[SMOKE] arsenal dmg pulse=") + str(d_pulse) + str(" beam=") + str(d_beam) + str(" chest=") + str(d_chest) + str(" salvo=") + str(d_salvo) + str(" flame=") + str(d_flame) + str(" sweep=") + str(d_sweep) + str(" shock=") + str(d_shock) + str(" fracture=") + str(d_fract))
			# 9) Melee combo (F) — move Blue to arm's reach.
			p2_3d.global_position = Vector3(P1_3D_SPAWN.x, 0.9, P1_3D_SPAWN.z - 1.6)
			await get_tree().create_timer(0.25).timeout
			GameManager._health[2] = 100.0
			wpn2.call("clear_all")
			wpn2.call("do_melee", p1_3d.call("_rig"))
			await get_tree().create_timer(0.45).timeout
			var d_melee: float = 100.0 - GameManager.get_health(2)
			# 10) Dive Slam (E while flying)
			p2_3d.global_position = Vector3(P1_3D_SPAWN.x + 1.2, 0.9, P1_3D_SPAWN.z - 0.6)
			GameManager._health[2] = 100.0
			wpn2.call("clear_all")
			p1_3d.call("_set_flying", true, true)
			await get_tree().create_timer(0.25).timeout
			wpn2.call("set_controls", false, false, false, "slam")
			var waited: float = 0.0
			while waited < 2.0 and bool(wpn2.get("slam_diving")):
				await get_tree().create_timer(0.1).timeout
				waited += 0.1
			await get_tree().create_timer(0.15).timeout
			var d_slam: float = 100.0 - GameManager.get_health(2)
			p1_3d.call("_set_flying", false)
			_slog(str("[SMOKE] arsenal dmg melee=") + str(d_melee) + str(" dive_slam=") + str(d_slam) + str(" (waited ") + str(waited) + str("s)"))
			wpn2.set("manual_controls", false)
			p1_3d.call("reset_state", P1_3D_SPAWN)
			p2_3d.call("reset_state", P2_3D_SPAWN)
		if shd:
			# ── P2 shield kit: Guard, Perfect Guard parry, Aegis Field, Evade ────
			shd.set("manual_controls", true)
			shd.call("reset_state")
			p2_3d.global_position = Vector3(P1_3D_SPAWN.x, 0.9, P1_3D_SPAWN.z - 2.6)
			p2_3d.velocity = Vector3.ZERO
			await get_tree().create_timer(0.3).timeout
			GameManager._health[2] = 100.0
			shd.call("set_guard", true)
			await get_tree().create_timer(0.25).timeout
			GameManager.apply_damage(2, 50.0, p1_3d.global_position, "test")
			var g_guard: float = 100.0 - GameManager.get_health(2)
			shd.call("set_guard", false)
			await get_tree().create_timer(0.12).timeout
			GameManager._health[2] = 100.0
			GameManager._health[1] = 100.0
			shd.call("set_guard", true)
			GameManager.apply_damage(2, 50.0, p1_3d.global_position, "test")
			var g_parry: float = 100.0 - GameManager.get_health(2)
			var g_riposte: float = 100.0 - GameManager.get_health(1)
			shd.call("set_guard", false)
			await get_tree().create_timer(0.7).timeout
			shd.call("try_field")
			var absorbed: int = 0
			var leak: float = 0.0
			for _i in range(4):
				GameManager._health[2] = 100.0
				GameManager.apply_damage(2, 30.0, p1_3d.global_position, "test")
				var took: float = 100.0 - GameManager.get_health(2)
				if took <= 0.01:
					absorbed += 1
				else:
					leak = took
				await get_tree().create_timer(0.22).timeout
			await get_tree().create_timer(0.6).timeout
			shd.call("reset_state")
			GameManager._health[2] = 100.0
			shd.call("try_dodge", false)
			GameManager.apply_damage(2, 40.0, p1_3d.global_position, "test")
			var g_dodge: float = 100.0 - GameManager.get_health(2)
			await get_tree().create_timer(0.8).timeout
			_slog(str("[SMOKE] shield guard=") + str(g_guard) + str(" (expect 9) parry=") + str(g_parry) + str(" (0) riposte=") + str(g_riposte) + str(" (20) field_absorbed=") + str(absorbed) + str("/3 leak=") + str(leak) + str(" dodge_iframe=") + str(g_dodge) + str(" state=") + str(shd.call("aegis_state")))
			shd.set("manual_controls", false)
			GameManager._health[1] = 100.0
			GameManager._health[2] = 100.0
			p1_3d.call("reset_state", P1_3D_SPAWN)
			p2_3d.call("reset_state", P2_3D_SPAWN)
			# Posed screenshots: Aegis Field + Core Burst beam, then Guard + Salvo.
			if DisplayServer.get_name() != "headless":
				p2_3d.global_position = Vector3(P1_3D_SPAWN.x, 0.9, P1_3D_SPAWN.z - 3.4)
				await get_tree().create_timer(0.35).timeout
				for _k in range(4):
					var cp3: Vector3 = cam.global_position
					var dv3: Vector3 = (p2_3d.global_position + Vector3.UP * 1.1) - cp3
					cam.set("_yaw", atan2(-dv3.x, -dv3.z))
					cam.set("_pitch", clampf(atan2(dv3.y, Vector2(dv3.x, dv3.z).length()), -1.43, 1.43))
					await get_tree().create_timer(0.15).timeout
				_slog("[SMOKE] pose A: field + chest")
				shd.call("try_field")
				wpn2.call("clear_all")
				wpn2.call("_try_special", "chest", "CORE BURST")
				await get_tree().create_timer(0.68).timeout
				await _smoke_shot("aegis_smoke_6_aegis_beam")
				await get_tree().create_timer(0.9).timeout
				shd.set("manual_controls", true)
				shd.call("reset_state")
				shd.call("set_guard", true)
				wpn2.call("clear_all")
				wpn2.call("_try_special", "salvo", "SHOULDER SALVO")
				await get_tree().create_timer(0.52).timeout
				await _smoke_shot("aegis_smoke_7_guard_salvo")
				shd.call("set_guard", false)
				shd.set("manual_controls", false)
				await get_tree().create_timer(0.4).timeout
				p1_3d.call("reset_state", P1_3D_SPAWN)
				p2_3d.call("reset_state", P2_3D_SPAWN)
				# Blue Iron Man close-up: P2's 3D armour, no shield in the way.
				p2_3d.global_position = Vector3(P1_3D_SPAWN.x + 1.15, 0.9, P1_3D_SPAWN.z - 2.75)
				p2_3d.velocity = Vector3.ZERO
				await get_tree().create_timer(0.3).timeout
				for _k in range(4):
					var cp4: Vector3 = cam.global_position
					var dv4: Vector3 = (p2_3d.global_position + Vector3.UP * 1.15) - cp4
					cam.set("_yaw", atan2(-dv4.x, -dv4.z))
					cam.set("_pitch", clampf(atan2(dv4.y, Vector2(dv4.x, dv4.z).length()), -1.43, 1.43))
					await get_tree().create_timer(0.15).timeout
				await _smoke_shot("aegis_smoke_8_blue_iron_man")
				p2_3d.call("reset_state", P2_3D_SPAWN)
		# P2 clone planting through the crosshair path (bird's-eye preset is gone).
		if p2_3d.has_method("_implant_clone_at"):
			p2_3d.call("_implant_clone_at", Vector3(-11.0, 0.9, -11.0))
			await get_tree().create_timer(0.25).timeout
			var clones: Array = []
			for c in get_tree().get_nodes_in_group("p2_body_3d"):
				if c != p2_3d and bool(c.get("is_idle_clone")):
					clones.append(c)
			_slog(str("[SMOKE] clones_planted=") + str(clones.size()))
			for c in clones:
				c.queue_free()
		# ── Ant-Man Pym powers (P2 in 3D): shrink / giant / punch / stomp ────
		var ant = p2_3d.get("_ant")
		if ant:
			ant.set("manual_controls", true)
			ant.call("reset_state")
			p1_3d.call("reset_state", P1_3D_SPAWN)
			p2_3d.call("reset_state", P2_3D_SPAWN)
			p2_3d.global_position = Vector3(P1_3D_SPAWN.x, 0.05, P1_3D_SPAWN.z - 1.5)
			p2_3d.velocity = Vector3.ZERO
			await get_tree().create_timer(0.35).timeout
			var face_d: Vector3 = p1_3d.global_position - p2_3d.global_position
			p2_3d.call("_sync_visual_yaw", atan2(-face_d.x, -face_d.z))
			await get_tree().create_timer(0.1).timeout
			# 1) SHRINK: 0.24x, capsule shrinks, takes 42% damage, 6 dmg ant sting.
			GameManager._health[1] = 100.0
			GameManager._health[2] = 100.0
			ant.call("toggle_shrink")
			await get_tree().create_timer(0.7).timeout
			var a_tiny: Dictionary = ant.call("ant_state")
			GameManager.apply_damage(2, 40.0, p1_3d.global_position, "test")
			var dmg_tiny: float = 100.0 - GameManager.get_health(2)
			GameManager._health[2] = 100.0
			p2_3d.call("_sync_visual_yaw", atan2(-face_d.x, -face_d.z))
			ant.call("try_punch")
			await get_tree().create_timer(0.1).timeout
			var dmg_p_tiny: float = 100.0 - GameManager.get_health(1)
			await get_tree().create_timer(0.6).timeout
			# 2) GIANT: 2.7x, capsule grows, takes 62% damage, 32 dmg punch + 34 dmg stomp.
			GameManager._health[1] = 100.0
			ant.call("toggle_giant")
			await get_tree().create_timer(0.95).timeout
			var a_giant: Dictionary = ant.call("ant_state")
			GameManager.apply_damage(2, 40.0, p1_3d.global_position, "test")
			var dmg_giant: float = 100.0 - GameManager.get_health(2)
			GameManager._health[2] = 100.0
			GameManager._health[1] = 100.0
			var p1_before: Vector3 = p1_3d.global_position
			p2_3d.call("_sync_visual_yaw", atan2(-face_d.x, -face_d.z))
			ant.call("try_punch")
			await get_tree().create_timer(0.35).timeout
			var dmg_p_giant: float = 100.0 - GameManager.get_health(1)
			var kb_giant: float = p1_3d.global_position.distance_to(p1_before)
			GameManager._health[1] = 100.0
			await get_tree().create_timer(0.7).timeout
			p1_3d.global_position = p2_3d.global_position + Vector3(0.0, 0.05, -3.0)
			p1_3d.velocity = Vector3.ZERO
			await get_tree().create_timer(0.25).timeout
			var p1_before2: Vector3 = p1_3d.global_position
			var st_ok: bool = bool(ant.call("try_stomp"))
			await get_tree().create_timer(0.3).timeout
			var dmg_stomp: float = 100.0 - GameManager.get_health(1)
			var kb_stomp: float = p1_3d.global_position.distance_to(p1_before2)
			var st_again: bool = bool(ant.call("try_stomp"))
			await get_tree().create_timer(0.35).timeout
			# 3) Back to normal size.
			ant.call("toggle_giant")
			await get_tree().create_timer(0.75).timeout
			var a_norm: Dictionary = ant.call("ant_state")
			_slog(str("[SMOKE] antman tiny=") + str(a_tiny) + str(" in_tiny_dmg=") + str(dmg_tiny) + str(" (16.8) tiny_punch=") + str(dmg_p_tiny) + str(" (6)"))
			_slog(str("[SMOKE] antman giant=") + str(a_giant) + str(" in_giant_dmg=") + str(dmg_giant) + str(" (24.8) giant_punch=") + str(dmg_p_giant) + str(" (32) kb=") + str(snappedf(kb_giant, 0.01)))
			_slog(str("[SMOKE] antman stomp_ok=") + str(st_ok) + str(" dmg=") + str(dmg_stomp) + str(" (34) kb=") + str(snappedf(kb_stomp, 0.01)) + str(" cd_blocks=") + str(not st_again) + str(" normal=") + str(a_norm.get("size")) + str("/") + str(snappedf(float(a_norm.get("scale", 0.0)), 0.01)))
			if DisplayServer.get_name() != "headless" and cam:
				# Posed shots: Blue tiny beside Red, then giant.
				p1_3d.call("reset_state", P1_3D_SPAWN)
				p2_3d.call("reset_state", P2_3D_SPAWN)
				p2_3d.global_position = Vector3(P1_3D_SPAWN.x + 1.0, 0.05, P1_3D_SPAWN.z - 2.6)
				p2_3d.velocity = Vector3.ZERO
				ant.call("toggle_shrink")
				await get_tree().create_timer(0.85).timeout
				for _k in range(4):
					var cp5: Vector3 = cam.global_position
					var dv5: Vector3 = (p2_3d.global_position + Vector3.UP * 0.22) - cp5
					cam.set("_yaw", atan2(-dv5.x, -dv5.z))
					cam.set("_pitch", clampf(atan2(dv5.y, Vector2(dv5.x, dv5.z).length()), -1.43, 1.43))
					await get_tree().create_timer(0.15).timeout
				await _smoke_shot("aegis_smoke_9_ant_tiny")
				ant.call("toggle_shrink")
				await get_tree().create_timer(0.6).timeout
				ant.call("toggle_giant")
				p2_3d.global_position = Vector3(P1_3D_SPAWN.x + 1.16, 0.05, P1_3D_SPAWN.z - 4.2)
				p2_3d.velocity = Vector3.ZERO
				await get_tree().create_timer(1.0).timeout
				for _k in range(4):
					var cp6: Vector3 = cam.global_position
					var dv6: Vector3 = (p2_3d.global_position + Vector3.UP * 1.7) - cp6
					cam.set("_yaw", atan2(-dv6.x, -dv6.z))
					cam.set("_pitch", clampf(atan2(dv6.y, Vector2(dv6.x, dv6.z).length()), -1.43, 1.43))
					await get_tree().create_timer(0.15).timeout
				await _smoke_shot("aegis_smoke_10_ant_giant")
			# Camera follow: the AEGIS shoulder rig must track Blue's body height.
			if cam:
				ant.call("reset_state")
				cam.set("target", p2_3d)
				ant.call("toggle_shrink")
				await get_tree().create_timer(1.1).timeout
				var eh_tiny: float = float(p2_3d.call("body_eye_height"))
				var cy_tiny: float = cam.global_position.y - p2_3d.global_position.y
				var cd_tiny: float = Vector2(cam.global_position.x - p2_3d.global_position.x, cam.global_position.z - p2_3d.global_position.z).length()
				ant.call("toggle_giant")
				await get_tree().create_timer(1.25).timeout
				var eh_giant: float = float(p2_3d.call("body_eye_height"))
				var cy_giant: float = cam.global_position.y - p2_3d.global_position.y
				var cd_giant: float = Vector2(cam.global_position.x - p2_3d.global_position.x, cam.global_position.z - p2_3d.global_position.z).length()
				ant.call("toggle_giant")
				await get_tree().create_timer(0.3).timeout
				cam.set("target", p1_3d)
				_slog(str("[SMOKE] cam_ant follow eh_tiny=") + str(snappedf(eh_tiny, 0.01)) + str(" cam_y=") + str(snappedf(cy_tiny, 0.01)) + str(" dist=") + str(snappedf(cd_tiny, 0.01)) + str(" | eh_giant=") + str(snappedf(eh_giant, 0.01)) + str(" cam_y=") + str(snappedf(cy_giant, 0.01)) + str(" dist=") + str(snappedf(cd_giant, 0.01)) + str(" | delta_y=") + str(snappedf(cy_giant - cy_tiny, 0.01)) + str(" (expect ~3.30)"))
			ant.call("reset_state")
			ant.set("manual_controls", false)
			GameManager._health[1] = 100.0
			GameManager._health[2] = 100.0
			p1_3d.call("reset_state", P1_3D_SPAWN)
			p2_3d.call("reset_state", P2_3D_SPAWN)
		await get_tree().create_timer(0.1).timeout
		p1_3d.call("reset_state", P1_3D_SPAWN)
		p2_3d.call("reset_state", P2_3D_SPAWN)

	# Dimension swap round-trip (2D <-> 3D) must keep the camera + suit alive.
	GameManager.is_3d_mode = false
	GameManager.mode_changed.emit(false)
	await get_tree().create_timer(0.35).timeout
	_slog(str("[SMOKE] swapped_to_2d cam_valid=") + str((cam != null and is_instance_valid(cam))) + str(" fov=") + str((cam.fov if cam else 0.0)))
	_slog(str("[SMOKE] 2d p1=") + str((p1_2d.global_position if p1_2d else Vector2.ZERO)) + str(" p2=") + str((p2_2d.global_position if p2_2d else Vector2.ZERO)) + str(" <- 3d p1=") + str((p1_3d.global_position if p1_3d else Vector3.ZERO)) + str(" p2=") + str((p2_3d.global_position if p2_3d else Vector3.ZERO)))
	# 2D shadow-arena check: same walls/bounds as 3D, graph builds cleanly.
	if p1_2d and p2_2d:
		_slog(str("[SMOKE] 2d_spawns p1=") + str(P1_2D_SPAWN) + str(" p2=") + str(P2_2D_SPAWN) + str(" (3d shadows: ") + str(Vector2(P1_3D_SPAWN.x, P1_3D_SPAWN.z) * 32.0) + str(" / ") + str(Vector2(P2_3D_SPAWN.x, P2_3D_SPAWN.z) * 32.0) + str(")"))
		var g2 = (load("res://Scripts/TacticalGraph2D.gd") as GDScript).new()
		g2.call("build_graph", p2_2d.get_world_2d().direct_space_state)
		var ids2: Array = g2.call("get_all_node_ids")
		var node_floor: int = g2.call("get_nearest_node_id", Vector2(-255.0, 354.0))
		var node_shelf: int = g2.call("get_nearest_node_id", Vector2(-240.0, -174.0))
		var node_top_c: int = g2.call("get_nearest_node_id", Vector2(240.0, 82.0))
		var pth_floor: Array = g2.call("get_path_positions", P1_2D_SPAWN, node_floor)
		var pth_shelf: Array = g2.call("get_path_positions", P1_2D_SPAWN, node_shelf)
		var pth_c: Array = g2.call("get_path_positions", P1_2D_SPAWN, node_top_c)
		_slog(str("[SMOKE] graph2d nodes=") + str(ids2.size()) + str(" floor_path=") + str(pth_floor.size()) + str(" shelf_path=") + str(pth_shelf.size()) + str(" wallC_path=") + str(pth_c.size()))
		# 2D roles: Blue (P2) wields the AEGIS 2D attack kit, Red (P1) grapples.
		var wpn2d = p2_2d.get("_weapon")
		_slog(str("[SMOKE] 2d_roles armed1=") + str(GameManager.is_armed(1)) + str(" armed2=") + str(GameManager.is_armed(2)) + str(" p1_cable=") + str(p1_2d.get("_cable") != null) + str(" p2_weapon2d=") + str(wpn2d != null))
		if wpn2d:
			wpn2d.set("manual_controls", true)
			p1_2d.call("reset_state", P1_2D_SPAWN)
			p2_2d.call("reset_state", P2_2D_SPAWN)
			_smoke_place_2d(-150.0, 150.0)
			wpn2d.set("manual_aim", Vector2(150.0, 324.0))
			await get_tree().create_timer(0.25).timeout
			# 1) Palm Repulsor x3 -> 12 + 12 + twin 24
			_smoke_heal()
			for _i in range(3):
				wpn2d.call("_fire_pulse")
				await get_tree().create_timer(0.06).timeout
			var d_p: float = 100.0 - GameManager.get_health(1)
			# 2) Twin Repulsor Beam (hold)
			_smoke_heal()
			wpn2d.call("set_controls", false, true, false, "")
			await get_tree().create_timer(0.32).timeout
			wpn2d.call("set_controls", false, false, false, "")
			var d_b: float = 100.0 - GameManager.get_health(1)
			# 3) Core Burst
			_smoke_heal()
			wpn2d.call("_try_special", "chest", "CORE BURST")
			await get_tree().create_timer(1.25).timeout
			var d_c: float = 100.0 - GameManager.get_health(1)
			# 4) Shoulder Salvo
			_smoke_heal()
			wpn2d.call("_try_special", "salvo", "SHOULDER SALVO")
			await get_tree().create_timer(1.5).timeout
			var d_s: float = 100.0 - GameManager.get_health(1)
			# 5) Fire Jets
			_smoke_heal()
			wpn2d.call("set_controls", false, false, true, "")
			await get_tree().create_timer(0.5).timeout
			wpn2d.call("set_controls", false, false, false, "")
			await get_tree().create_timer(0.3).timeout
			var d_j: float = 100.0 - GameManager.get_health(1)
			# 6) Solar Sweep
			_smoke_heal()
			_smoke_place_2d(-150.0, 150.0)
			wpn2d.call("_try_special", "sweep", "SOLAR SWEEP")
			await get_tree().create_timer(1.7).timeout
			var d_w: float = 100.0 - GameManager.get_health(1)
			# 7) Shock Wave
			_smoke_heal()
			_smoke_place_2d(-150.0, 0.0)
			await get_tree().create_timer(0.1).timeout
			wpn2d.call("_try_special", "shock", "SHOCK WAVE")
			await get_tree().create_timer(0.15).timeout
			var d_k: float = 100.0 - GameManager.get_health(1)
			# 8) Fracture
			_smoke_heal()
			_smoke_place_2d(-150.0, 150.0)
			await get_tree().create_timer(0.1).timeout
			wpn2d.call("_try_special", "fracture", "FRACTURE")
			await get_tree().create_timer(0.65).timeout
			var d_f: float = 100.0 - GameManager.get_health(1)
			# 9) Melee (jab)
			_smoke_heal()
			_smoke_place_2d(-150.0, -80.0)
			await get_tree().create_timer(0.15).timeout
			wpn2d.call("do_melee")
			await get_tree().create_timer(0.3).timeout
			var d_m: float = 100.0 - GameManager.get_health(1)
			# 10) C4 throw + detonate
			_smoke_heal()
			_smoke_place_2d(-150.0, 110.0)
			await get_tree().create_timer(0.15).timeout
			wpn2d.call("_try_special", "bomb", "C4")
			await get_tree().create_timer(0.5).timeout
			wpn2d.call("_try_special", "detonate", "DETONATE")
			await get_tree().create_timer(0.2).timeout
			var d_o: float = 100.0 - GameManager.get_health(1)
			_slog(str("[SMOKE] 2d aegis dmg pulse3=") + str(d_p) + str(" (expect 48) beam=") + str(d_b) + str(" chest=") + str(d_c) + str(" salvo=") + str(d_s) + str(" jets=") + str(d_j) + str(" sweep=") + str(d_w) + str(" (20) shock=") + str(d_k) + str(" (22) fracture=") + str(d_f) + str(" (45) melee=") + str(d_m) + str(" (8) c4=") + str(d_o) + str(" (30)"))
			wpn2d.set("manual_controls", false)
			_smoke_heal()
			p1_2d.call("reset_state", P1_2D_SPAWN)
			p2_2d.call("reset_state", P2_2D_SPAWN)
	if DisplayServer.get_name() != "headless":
		await get_tree().create_timer(0.3).timeout
		await _smoke_shot("aegis_smoke_5_2d")
	GameManager.is_3d_mode = true
	GameManager.mode_changed.emit(true)
	await get_tree().create_timer(0.45).timeout
	_slog(str("[SMOKE] swapped_to_3d cam_valid=") + str((cam != null and is_instance_valid(cam))) + str(" fov=") + str((cam.fov if cam else 0.0)) + str(" cam_pos=") + str((cam.global_position if cam else Vector3.ZERO)) + str(" yaw=") + str((cam.call("get_yaw") if cam else 0.0)))
	await get_tree().create_timer(0.3).timeout
	_slog(str("[SMOKE] DONE"))
	_dump_smoke()
	get_tree().quit()



## --ai-probe: automated playtest of the armed 3D AI fighter ("vs AI (Human Blue)").
## Boots a 1v1 round with the AI driving P1 (Iron Man), keeps the arena in 3D and
## the human target topped up, and logs what the AI does: attacks used, damage per
## attack, distance band, air time.
func _run_ai_probe() -> void:
	await get_tree().create_timer(0.2).timeout
	GameManager.ai_mode = true
	GameManager.ai_plays_as = 1
	GameManager.ai_difficulty = 2
	for a in OS.get_cmdline_user_args():
		if String(a).begins_with("--ai-probe-as="):
			GameManager.ai_plays_as = int(String(a).split("=")[1])
		elif String(a).begins_with("--ai-probe-diff="):
			GameManager.ai_difficulty = int(String(a).split("=")[1])
	GameManager.is_3d_mode = true
	_start_game()
	await get_tree().create_timer(0.5).timeout
	if GameManager.timer:
		GameManager.timer.stop()
	var wt = GameManager.get("_warning_timer")
	if wt:
		wt.stop()
	var ai = ai_controller
	var wpn = p1_3d.get("_weapon") if p1_3d else null
	var cam = env_3d.get_node_or_null("Camera3D") if env_3d else null
	if cam and p1_3d:
		_slog(str("[AIPROBE] default_cam_target=") + str(cam.get("target")) + str(" p2_3d=") + str(p2_3d))
		# Spectate the AI fighter: its camera must chase the fighter's facing/altitude.
		cam.call("set_targets", [p1_3d, p2_3d])
		cam.call("reset_view")
	_slog(str("[AIPROBE] start ai=") + str(ai != null) + str(" pid=") + str((ai.get("ai_player_id") if ai else -1)) + str(" diff=") + str((ai.get("ai_difficulty") if ai else -1)) + str(" p1_iron=") + str((p1_3d.get("_is_iron_man") if p1_3d else null)) + str(" weapon=") + str(wpn != null))
	if ai == null or wpn == null or p1_3d == null or p2_3d == null:
		_slog("[AIPROBE] ABORT missing ai/weapon/player")
		get_tree().quit()
		return
	var t: float = 0.0
	var air_time: float = 0.0
	var min_d: float = 999.0
	var max_d: float = 0.0
	var last_logged: int = 0
	var states_seen: Dictionary = {}
	var dmg_by_attack: Dictionary = {}
	var ant_ai = p2_3d.get("_ant")
	var last_p1_hp: float = float(GameManager.get_health(1))
	var last_ant_size: String = String(ant_ai.get("size_name")) if ant_ai else ""
	var ant_dmg_total: float = 0.0
	var ant_punches0: int = int(ant_ai.get("punches")) if ant_ai else 0
	var ant_stomps0: int = int(ant_ai.get("stomps")) if ant_ai else 0
	var last_hp: float = float(GameManager.get_health(2))
	var t_end: float = 24.0
	var shots: bool = DisplayServer.get_name() != "headless"
	var shot_i: int = 0
	while t < t_end:
		await get_tree().create_timer(0.1).timeout
		t += 0.1
		# Follow the AI's CURRENT body: after a Blue body-hop the original p2_3d is
		# an abandoned shell and the brain drives a clone.
		var lb3 = ai.get("_body_3d")
		if lb3 == null or not is_instance_valid(lb3):
			lb3 = p2_3d
		var other3 = p2_3d
		if ai.get("ai_player_id") == 2 and lb3 != null:
			other3 = lb3
		var d: float = Vector2(p1_3d.global_position.x - (other3 as Node3D).global_position.x,
			p1_3d.global_position.z - (other3 as Node3D).global_position.z).length()
		min_d = minf(min_d, d)
		max_d = maxf(max_d, d)
		if bool(p1_3d.get("_flying")):
			air_time += 0.1
		var hp: float = float(GameManager.get_health(2))
		if hp < last_hp - 0.05:
			var atk: String = str(ai.get("_f_atk"))
			if atk == "":
				atk = "(idle)"
			dmg_by_attack[atk] = float(dmg_by_attack.get(atk, 0.0)) + (last_hp - hp)
			last_hp = hp
		if hp < 50.0:
			# Keep the human target alive so the round never ends mid-probe.
			_smoke_heal()
			last_hp = float(GameManager.get_health(2))
		# AI as Blue (unarmed 3D defender): watch the Ant-Man kit in action.
		if lb3 != null and lb3 != p2_3d:
			var a2 = lb3.get("_ant")
			if a2 != null and is_instance_valid(a2):
				if ant_ai == null or ant_ai != a2:
					ant_ai = a2
					_slog(str("[AIPROBE] t=") + str(snappedf(t, 0.1)) + str(" hopped_to=") + str(lb3) + str(" ant=") + str(a2))
		if ant_ai:
			var p1_hp: float = float(GameManager.get_health(1))
			if p1_hp < last_p1_hp - 0.05:
				ant_dmg_total += last_p1_hp - p1_hp
				_slog(str("[AIPROBE] t=") + str(snappedf(t, 0.1)) + str(" ant_hit dmg=") + str(snappedf(last_p1_hp - p1_hp, 0.01)) + str(" size=") + str(ant_ai.get("size_name")) + str(" p1_hp=") + str(snappedf(p1_hp, 0.01)) + str(" dist=") + str(snappedf(d, 0.01)))
			last_p1_hp = p1_hp
			var cur_size: String = String(ant_ai.get("size_name"))
			if cur_size != last_ant_size:
				last_ant_size = cur_size
				_slog(str("[AIPROBE] t=") + str(snappedf(t, 0.1)) + str(" ant_size=") + str(cur_size) + str(" scale=") + str(snappedf(float(ant_ai.get("size_cur")), 0.01)) + str(" dist=") + str(snappedf(d, 0.01)) + str(" p1_hp=") + str(snappedf(p1_hp, 0.01)))
			if p1_hp < 50.0:
				_smoke_heal()
				last_p1_hp = float(GameManager.get_health(1))
		states_seen[int(ai.get("_f_state"))] = true
		var fl: Array = ai.get("_f_log")
		while last_logged < fl.size():
			_slog(str("[AIPROBE] t=") + str(snappedf(t, 0.1)) + str(" attack=") + str(fl[last_logged]) + str(" p1=") + str(p1_3d.global_position.snapped(Vector3.ONE * 0.01)) + str(" p2=") + str(p2_3d.global_position.snapped(Vector3.ONE * 0.01)))
			last_logged += 1
		if shots and shot_i < 4 and t >= 1.5 + float(shot_i) * 5.5:
			shot_i += 1
			if cam:
				_slog(str("[AIPROBE] cam t=") + str(snappedf(t, 0.1)) + str(" yaw=") + str(snappedf(float(cam.call("get_yaw")), 0.01)) + str(" rig_yaw=") + str(snappedf(float(p1_3d.get("_visual_yaw")), 0.01)) + str(" pitch=") + str(snappedf(float(cam.get("_pitch")), 0.01)) + str(" fov=") + str(snappedf(float(cam.fov), 0.1)) + str(" cam_pos=") + str(cam.global_position.snapped(Vector3.ONE * 0.01)) + str(" p1=") + str(p1_3d.global_position.snapped(Vector3.ONE * 0.01)))
			await _smoke_shot("ai_probe_%d" % shot_i)
	# ── C4 bomb check (T): lob one at a target 6 m ahead and confirm the AI
	#    self-detonation in Bomb.gd fires (bomb leaves the stuck group).
	var bhp: float = float(GameManager.get_health(2))
	if bhp < 50.0:
		_smoke_heal()
		bhp = float(GameManager.get_health(2))
	var adir: Vector3 = ai.get("_virt_aim_dir_3d")
	adir.y = 0.0
	if adir.length_squared() < 0.01:
		adir = Vector3(1, 0, 0)
	adir = adir.normalized()
	p2_3d.global_position = Vector3(p1_3d.global_position.x + adir.x * 6.0, 0.05, p1_3d.global_position.z + adir.z * 6.0)
	p2_3d.velocity = Vector3.ZERO
	await get_tree().create_timer(0.25).timeout
	wpn.call("_handle_press", "bomb")
	await get_tree().create_timer(0.9).timeout
	var b1: int = get_tree().get_nodes_in_group("sticky_bombs_3d").size()
	await get_tree().create_timer(3.6).timeout
	var b2: int = get_tree().get_nodes_in_group("sticky_bombs_3d").size()
	_slog(str("[AIPROBE] bomb stuck=") + str(b1) + str(" left_after=") + str(b2) + str(" window_dmg=") + str(bhp - float(GameManager.get_health(2))))
	var fl2: Array = ai.get("_f_log")
	var counts: Dictionary = {}
	for k in fl2:
		counts[k] = int(counts.get(k, 0)) + 1
	_slog(str("[AIPROBE] summary time=") + str(t_end) + str(" attacks=") + str(fl2.size()) + str(" counts=") + str(counts))
	_slog(str("[AIPROBE] dmg_by_attack=") + str(dmg_by_attack))
	_slog(str("[AIPROBE] dist min=") + str(snappedf(min_d, 0.01)) + str(" max=") + str(snappedf(max_d, 0.01)) + str(" air_time=") + str(snappedf(air_time, 0.1)) + str(" states=") + str(states_seen.keys()))
	_slog(str("[AIPROBE] p1_pos=") + str(p1_3d.global_position.snapped(Vector3.ONE * 0.01)) + str(" flying=") + str(p1_3d.get("_flying")) + str(" p2_pos=") + str(p2_3d.global_position.snapped(Vector3.ONE * 0.01)) + str(" p2_hp=") + str(GameManager.get_health(2)) + str(" p1_hp=") + str(GameManager.get_health(1)))
	if ant_ai:
		_slog(str("[AIPROBE] antman state=") + str(ant_ai.call("ant_state")) + str(" total_dmg=") + str(snappedf(ant_dmg_total, 0.1)) + str(" punches=") + str(int(ant_ai.get("punches")) - ant_punches0) + str(" stomps=") + str(int(ant_ai.get("stomps")) - ant_stomps0))
	_slog("[AIPROBE] DONE")
	_dump_smoke()
	get_tree().quit()


var _smoke_lines: Array = []

func _slog(s: String) -> void:
	printerr(s)
	_smoke_lines.append(s)
	var f := FileAccess.open("res://_smoke_result.txt", FileAccess.READ_WRITE)
	if f == null:
		f = FileAccess.open("res://_smoke_result.txt", FileAccess.WRITE)
	if f:
		f.seek_end()
		f.store_line(s)
		f.close()

func _smoke_heal() -> void:
	var h = GameManager.get("_health")
	if h is Dictionary:
		h[1] = GameManager.max_health
		h[2] = GameManager.max_health
	GameManager.health_changed.emit(1, GameManager.max_health, GameManager.max_health)
	GameManager.health_changed.emit(2, GameManager.max_health, GameManager.max_health)


func _smoke_place_2d(x2: float, x1: float) -> void:
	if p2_2d and is_instance_valid(p2_2d):
		p2_2d.global_position = Vector2(x2, 324.0)
		p2_2d.velocity = Vector2.ZERO
	if p1_2d and is_instance_valid(p1_2d):
		p1_2d.global_position = Vector2(x1, 324.0)
		p1_2d.velocity = Vector2.ZERO


func _dump_smoke() -> void:
	var f := FileAccess.open("res://_smoke_result.txt", FileAccess.WRITE)
	if f:
		f.store_string("\n".join(PackedStringArray(_smoke_lines)))
		f.close()

func _smoke_shot(tag: String) -> void:
	await RenderingServer.frame_post_draw
	var vp := get_viewport()
	if vp == null:
		return
	var img := vp.get_texture().get_image()
	if img == null:
		return
	img.save_png("res://" + tag + ".png")
	var small: Image = img.duplicate()
	var sw: int = 800
	small.resize(sw, int(float(sw) * float(img.get_height()) / float(img.get_width())), Image.INTERPOLATE_LANCZOS)
	small.save_jpg("res://" + tag + ".jpg", 0.82)
	_slog(str("[SMOKE] shot=") + str(tag) + str(" ") + str(img.get_width()) + str("x") + str(img.get_height()))


func _save_screenshot(filename: String) -> void:
	await RenderingServer.frame_post_draw
	var vp := get_viewport()
	if vp:
		var img := vp.get_texture().get_image()
		if img:
			var path1 := "res://" + filename
			img.save_png(path1)
			var path2 := "C:/Users/Victus/.gemini/antigravity-ide/brain/677cbcc5-5a70-44a7-9ad7-80600f63f5f2/" + filename
			img.save_png(path2)
			print("[VISUAL TEST SCREENSHOT SAVED] ", path1, " & ", path2)


func _cli_on_match_start() -> void:
	if _spawned_3d.is_empty():
		_start_game()


func _start_game() -> void:
	if env_3d and is_instance_valid(env_3d):
		if _spawned_3d.is_empty():
			_sync_roster_bodies()
		return
	if menu_instance and is_instance_valid(menu_instance):
		menu_instance.queue_free()
		menu_instance = null
	GameManager.ensure_roster()
	_build_3d_environment()
	_build_2d_environment()
	_build_hud()
	GameManager.mode_changed.connect(_on_mode_changed)
	_on_mode_changed(GameManager.is_3d_mode)
	GameManager.match_restarted.connect(_on_match_restarted)
	if not GameManager.custom_map_changed.is_connected(_on_custom_map_changed):
		GameManager.custom_map_changed.connect(_on_custom_map_changed)
	if not GameManager.bomb_spawned.is_connected(_spawn_bomb_networked):
		GameManager.bomb_spawned.connect(_spawn_bomb_networked)
	if GameManager.ai_mode or GameManager.bot_pids.size() > 0:
		_setup_ai()
	if NetworkManager.is_online:
		if not NetworkManager.is_registered_netbus_handler("match_snapshot"):
			NetworkManager.register_handler("match_snapshot", _on_netbus_match_snapshot)
		if not NetworkManager.is_registered_netbus_handler("snap"):
			NetworkManager.register_handler("snap", _on_netbus_snap)
		if not NetworkManager.is_registered_netbus_handler("gloo_req"):
			NetworkManager.register_handler("gloo_req", _on_netbus_gloo_req)
		if not NetworkManager.is_registered_netbus_handler("gloo_hit"):
			NetworkManager.register_handler("gloo_hit", _on_netbus_gloo_hit)
		if not NetworkManager.is_registered_netbus_handler("gloo_break"):
			NetworkManager.register_handler("gloo_break", _on_netbus_gloo_break)
		if not NetworkManager.is_registered_netbus_handler("gloo_state"):
			NetworkManager.register_handler("gloo_state", _on_netbus_gloo_state)
		if not NetworkManager.is_registered_netbus_handler("gloo_spawn"):
			NetworkManager.register_handler("gloo_spawn", _on_netbus_gloo_spawn)
		if not NetworkManager.is_registered_netbus_handler("bomb_explode"):
			NetworkManager.register_handler("bomb_explode", _on_netbus_bomb_explode)
		if NetworkManager.is_server_authority():
			NetworkManager.is_game_started = true
			if NetworkManager.get_roster().size() >= 2 or GameManager.bot_pids.size() > 0:
				GameManager.start_pre_game_countdown(3.0)
			else:
				GameManager.set_round_state(GameManager.ROUND_LOBBY)
			if not NetworkManager.is_registered_netbus_handler("client_quit"):
				NetworkManager.register_handler("client_quit", _on_netbus_client_quit)
		_setup_network_authorities()
		NetworkManager.notify_client_ready()
		if not NetworkManager.peer_disconnected.is_connected(_on_peer_disconnected):
			NetworkManager.peer_disconnected.connect(_on_peer_disconnected)
		if not NetworkManager.peer_left.is_connected(_on_peer_left):
			NetworkManager.peer_left.connect(_on_peer_left)
		if NetworkManager.is_host and not NetworkManager.client_ready_for_sync.is_connected(_on_client_ready_for_sync):
			NetworkManager.client_ready_for_sync.connect(_on_client_ready_for_sync)
	else:
		GameManager.start_pre_game_countdown(3.0)


func _on_match_restarted() -> void:
	GameManager.ensure_roster()
	_sync_roster_bodies()
	var count := NetworkManager.get_roster().size()
	if NetworkManager.is_online and NetworkManager.is_server_authority():
		for w in _alive_gloo_walls():
			w.call("shatter")
		NetworkManager.send_to_clients("gloo_state", {"walls": []})
		if NetworkManager.get_roster().size() >= 2 or GameManager.bot_pids.size() > 0:
			GameManager.start_pre_game_countdown(3.0)
		else:
			GameManager.set_round_state(GameManager.ROUND_LOBBY)
		GameManager._broadcast_round_state()
	elif not NetworkManager.is_online:
		GameManager.start_pre_game_countdown(3.0)
	for pid in _spawned_3d.keys():
		var b = _spawned_3d[pid]
		if b and b.has_method("reset_state"):
			b.call("reset_state", _spawn_pos_3d(int(pid), count))
	for pid in _spawned_2d.keys():
		var b = _spawned_2d[pid]
		if b and b.has_method("reset_state"):
			var p3 := _spawn_pos_3d(int(pid), count)
			b.call("reset_state", Vector2(p3.x * 32.0, p3.z * 32.0))

	_on_mode_changed(true)
	if GameManager.ai_mode or GameManager.bot_pids.size() > 0:
		_setup_ai()
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	if env_3d and not (NetworkManager and NetworkManager.is_online):
		var cam3d = env_3d.get_node_or_null("Camera3D")
		if cam3d:
			cam3d.set("target", _human_3d())
			if cam3d.has_method("reset_view"):
				cam3d.call("reset_view")


## The human's 3D fighter: P1 normally, P2 in "vs AI (Human Blue)" (ai_plays_as == 1).
func _human_3d() -> Node3D:
	if GameManager and GameManager.ai_mode and GameManager.ai_plays_as == 1:
		return p2_3d
	return p1_3d


## The human's 2D fighter: Blue (P2) normally, Red (P1) in "vs AI (Human Red)"
## (ai_plays_as == 2) — matches _human_3d() so the camera always stays on the human.
func _human_2d() -> Node2D:
	if GameManager and GameManager.ai_mode and GameManager.ai_plays_as == 2:
		return p1_2d
	return p2_2d


func _on_peer_disconnected() -> void:
	if NetworkManager and NetworkManager.is_host:
		if NetworkManager.transport != "websocket":
			return
		NetworkManager.is_game_started = false
		if hud and hud.has_node("ModeLabel"):
			var lbl = hud.get_node("ModeLabel") as Label
			if lbl:
				lbl.text = "⚠️ PLAYER DISCONNECTED — ROOM STILL OPEN FOR RECONNECT!"
		return
	call_deferred("_on_peer_disconnected_client")


func _on_peer_disconnected_client() -> void:
	if NetworkManager:
		NetworkManager.stop()
	if "--netstat" in OS.get_cmdline_user_args() or "--netstat" in OS.get_cmdline_args():
		get_tree().quit()
		return
	get_tree().reload_current_scene()


## Authority replicates compact binary delta snapshots at 15 Hz (gloo walls are
## event-based; full Dictionary snapshots are sent once on client join only).
func _process(delta: float) -> void:
	_tick_safe_zones(delta)
	if not (NetworkManager and NetworkManager.is_online and NetworkManager.is_server_authority() \
			and NetworkManager.is_game_started):
		return
	for pid in _gloo_cd.keys():
		_gloo_cd[pid] = maxf(float(_gloo_cd[pid]) - delta, 0.0)
	_reconcile_gloo_auth()
	_snapshot_accum += delta
	if _snapshot_accum >= SNAP_INTERVAL:
		_snapshot_accum = 0.0
		_broadcast_binary_snapshots()


func _build_match_snapshot() -> Dictionary:
	var snap: Dictionary = {
		"round_state": GameManager.round_state,
		"is_3d": GameManager.is_3d_mode,
		"health": GameManager.get_health_map(),
		"scores": GameManager.get_score_map(),
		"transforms_3d": {},
		"transforms_2d": {},
	}
	for pid in _spawned_3d.keys():
		var b = _spawned_3d[pid]
		if b and is_instance_valid(b):
			snap["transforms_3d"][int(pid)] = {
				"pos": b.global_position,
				"vel": b.velocity,
				"yaw": float(b.get("_visual_yaw")),
			}
	for pid in _spawned_2d.keys():
		var b2 = _spawned_2d[pid]
		if b2 and is_instance_valid(b2):
			snap["transforms_2d"][int(pid)] = b2.global_position
	return snap


func apply_match_snapshot(snap: Dictionary) -> void:
	if snap.is_empty():
		return
	GameManager.apply_round_snapshot({
		"state": snap.get("round_state", GameManager.round_state),
		"is_3d": snap.get("is_3d", GameManager.is_3d_mode),
		"health": snap.get("health", {}),
		"scores": snap.get("scores", {}),
		"over": str(snap.get("round_state", "")) == GameManager.ROUND_ENDED,
	})
	var t3: Dictionary = snap.get("transforms_3d", {}) if snap.get("transforms_3d", {}) is Dictionary else {}
	for pid in t3.keys():
		var b = _node_for_pid_3d(int(pid))
		var d: Dictionary = t3[pid] if t3[pid] is Dictionary else {}
		if b and is_instance_valid(b) and d.has("pos") and b.has_method("apply_net_state"):
			b.call("apply_net_state", d["pos"], d.get("vel", Vector3.ZERO), float(d.get("yaw", 0.0)))
	var t2: Dictionary = snap.get("transforms_2d", {}) if snap.get("transforms_2d", {}) is Dictionary else {}
	for pid in t2.keys():
		var b2 = _node_for_pid_2d(int(pid))
		if b2 and is_instance_valid(b2) and t2[pid] is Vector2:
			b2.global_position = t2[pid]
	if snap.has("gloo_walls") and snap["gloo_walls"] is Array:
		_apply_gloo_state(snap["gloo_walls"])
	NetworkManager.is_game_started = true


func _on_netbus_match_snapshot(_t: String, payload: Dictionary, _sender_peer: int, _env: Dictionary) -> void:
	if NetworkManager.is_server_authority():
		return
	if _spawned_3d.is_empty() and NetworkManager.is_online:
		_start_game()
	apply_match_snapshot(payload)


# ── Binary delta snapshot codec ────────────────────────────────────────────────
# Header (8 B): u8 version, u8 flags(1=state,2=mode,4=full), u8 count, u8 rsv,
#               u16 seq, u8 state_enum, u8 is_3d.
# Record (4..23 B): u8 pid, u8 flags(1=hp,2=kills,4=3D,8=2D),
#                   [u16 hp*10], [u8 kills],
#                   [3xi16 pos_cm, 3xi16 vel_cm, i16 yaw*1000],
#                   [2xi16 pos2_px*4].
func _q_i16(v: float) -> int:
	return clampi(int(roundf(v)), -32767, 32767)


func _snap_state_to_enum(s: String) -> int:
	match s:
		GameManager.ROUND_LOBBY: return 0
		GameManager.ROUND_COUNTDOWN: return 1
		GameManager.ROUND_PLAYING: return 2
		GameManager.ROUND_ENDED: return 3
	return 2


func _snap_enum_to_state(v: int) -> String:
	match v:
		0: return GameManager.ROUND_LOBBY
		1: return GameManager.ROUND_COUNTDOWN
		3: return GameManager.ROUND_ENDED
	return GameManager.ROUND_PLAYING


func _put_i16(buf: PackedByteArray, off: int, val: int) -> void:
	var u: int = int(val) & 0xffff
	buf[off] = u & 0xff
	buf[off + 1] = (u >> 8) & 0xff


func _get_i16(buf: PackedByteArray, off: int) -> int:
	var u: int = int(buf[off]) | (int(buf[off + 1]) << 8)
	return u - 65536 if u >= 32768 else u


func _snap_quantized(pid: int) -> Dictionary:
	var b3 = _node_for_pid_3d(pid)
	var b2 = _node_for_pid_2d(pid)
	var p3 := Vector3.ZERO
	var v3 := Vector3.ZERO
	var yaw_q := 0
	if b3 and is_instance_valid(b3):
		p3 = b3.global_position
		v3 = b3.velocity
		yaw_q = int(roundf(float(b3.get("_visual_yaw")) * 1000.0))
	var p2 := Vector2.ZERO
	if b2 and is_instance_valid(b2):
		p2 = b2.global_position
	var hp_q := clampi(int(roundf(clampf(float(GameManager.get_health(pid)), 0.0, 100.0) * 10.0)), 0, 1000)
	var k_q := clampi(int(GameManager.get_score(pid)), 0, 255)
	return {
		"hp": hp_q, "k": k_q, "p3": p3, "p2": p2,
		"px": _q_i16(p3.x * 100.0), "py": _q_i16(p3.y * 100.0), "pz": _q_i16(p3.z * 100.0),
		"vx": _q_i16(v3.x * 100.0), "vy": _q_i16(v3.y * 100.0), "vz": _q_i16(v3.z * 100.0),
		"yaw": _q_i16(yaw_q),
		"x2": _q_i16(p2.x * 4.0), "y2": _q_i16(p2.y * 4.0),
	}


func _snap_encode_record(pid: int, q: Dictionary, flags: int) -> PackedByteArray:
	var rec := PackedByteArray()
	rec.append(pid)
	rec.append(flags)
	if flags & 1:
		rec.resize(rec.size() + 2)
		rec.encode_u16(rec.size() - 2, int(q["hp"]))
	if flags & 2:
		rec.append(int(q["k"]))
	if flags & 4:
		var base := rec.size()
		rec.resize(base + 14)
		_put_i16(rec, base + 0, int(q["px"]))
		_put_i16(rec, base + 2, int(q["py"]))
		_put_i16(rec, base + 4, int(q["pz"]))
		_put_i16(rec, base + 6, int(q["vx"]))
		_put_i16(rec, base + 8, int(q["vy"]))
		_put_i16(rec, base + 10, int(q["vz"]))
		_put_i16(rec, base + 12, int(q["yaw"]))
	if flags & 8:
		var base2 := rec.size()
		rec.resize(base2 + 4)
		_put_i16(rec, base2 + 0, int(q["x2"]))
		_put_i16(rec, base2 + 2, int(q["y2"]))
	return rec


func _broadcast_binary_snapshots() -> void:
	if not NetworkManager or not NetworkManager.is_online:
		return
	for peer_id in NetworkManager.get_peers():
		var p := int(peer_id)
		if p <= 0:
			continue
		var pkt := _build_binary_snapshot(p, false)
		_snap_stats["sent"] = int(_snap_stats["sent"]) + 1
		_snap_stats["bytes_sent"] = int(_snap_stats["bytes_sent"]) + pkt.size()
		NetworkManager.send_to_peer_unreliable(p, "snap", {"b": pkt})


func _build_binary_snapshot(peer_id: int, force_full: bool = false) -> PackedByteArray:
	var now := float(Time.get_ticks_msec()) / 1000.0
	var cache: Dictionary = _snap_cache.get(peer_id, {})
	if cache.is_empty() or force_full or (now - float(_snap_full_t.get(peer_id, 0.0))) >= SNAP_FULL_EVERY:
		cache = {"state": "", "is_3d": false, "pids": {}}
		_snap_full_t[peer_id] = now
		force_full = true
	var state := GameManager.round_state
	var is3d := GameManager.is_3d_mode
	var receiver := NetworkManager.get_pid_for_peer(peer_id)
	var rec3 = _node_for_pid_3d(receiver) if receiver > 0 else null
	var rec2 = _node_for_pid_2d(receiver) if receiver > 0 else null
	var rpos3: Vector3 = rec3.global_position if rec3 and is_instance_valid(rec3) else Vector3.ZERO
	var rpos2: Vector2 = rec2.global_position if rec2 and is_instance_valid(rec2) else Vector2.ZERO
	var out := PackedByteArray()
	out.resize(8)
	out[0] = SNAP_VERSION
	var hflags := 0
	if force_full or str(cache.get("state", "")) != state: hflags |= 1
	if force_full or bool(cache.get("is_3d", false)) != is3d: hflags |= 2
	if force_full: hflags |= 4
	out[1] = hflags
	out[6] = _snap_state_to_enum(state)
	out[7] = 1 if is3d else 0
	var pcache: Dictionary = cache.get("pids", {})
	var count := 0
	for entry in NetworkManager.get_roster():
		var pid := int(entry.get("pid", 0))
		if pid <= 0:
			continue
		var q := _snap_quantized(pid)
		var sig3 := "%d,%d,%d|%d,%d,%d|%d" % [int(q["px"]), int(q["py"]), int(q["pz"]), int(q["vx"]), int(q["vy"]), int(q["vz"]), int(q["yaw"])]
		var sig2 := "%d,%d" % [int(q["x2"]), int(q["y2"])]
		var prev: Dictionary = pcache.get(pid, {})
		var flags := 0
		if force_full or int(prev.get("hp", -1)) != int(q["hp"]): flags |= 1
		if force_full or int(prev.get("k", -1)) != int(q["k"]): flags |= 2
		# Interest management: only transmit transforms for nearby players.
		if receiver == pid or rpos3.distance_to(q["p3"]) <= SNAP_INTEREST_3D:
			if force_full or str(prev.get("t3", "")) != sig3: flags |= 4
		if receiver == pid or rpos2.distance_to(q["p2"]) <= SNAP_INTEREST_2D:
			if force_full or str(prev.get("t2", "")) != sig2: flags |= 8
		if flags == 0:
			continue
		out.append_array(_snap_encode_record(pid, q, flags))
		pcache[pid] = {"hp": int(q["hp"]), "k": int(q["k"]), "t3": sig3, "t2": sig2}
		count += 1
	_snap_seq = (_snap_seq + 1) & 0xFFFF
	out.encode_u16(4, _snap_seq)
	out[2] = clampi(count, 0, 255)
	out[3] = 0
	_snap_cache[peer_id] = {"state": state, "is_3d": is3d, "pids": pcache}
	return out


func _on_netbus_snap(_t: String, payload: Dictionary, _sender_peer: int, _env: Dictionary) -> void:
	if NetworkManager.is_server_authority():
		return
	var buf = payload.get("b", null)
	if buf is PackedByteArray:
		apply_binary_snapshot(buf as PackedByteArray)


func apply_binary_snapshot(buf: PackedByteArray) -> void:
	if buf.size() < 8 or int(buf[0]) != SNAP_VERSION:
		return
	var seq := int(buf.decode_u16(4))
	if _snap_seq_recv >= 0:
		if seq == _snap_seq_recv or (((seq - _snap_seq_recv) & 0xFFFF) > 32768):
			return
	_snap_seq_recv = seq
	_snap_stats["recv"] = int(_snap_stats["recv"]) + 1
	_snap_stats["bytes_recv"] = int(_snap_stats["bytes_recv"]) + buf.size()
	var state := _snap_enum_to_state(int(buf[6]))
	var is3d := int(buf[7]) != 0
	var hp_map: Dictionary = {}
	var score_map: Dictionary = {}
	var off := 8
	var count := mini(int(buf[2]), 32)
	for i in count:
		if off + 2 > buf.size():
			break
		var pid := int(buf[off])
		var flags := int(buf[off + 1])
		off += 2
		if pid <= 0 or pid > GameManager.MAX_PLAYERS:
			break
		if (flags & 1) and off + 2 <= buf.size():
			hp_map[pid] = float(buf.decode_u16(off)) / 10.0
			off += 2
		if (flags & 2) and off + 1 <= buf.size():
			score_map[pid] = int(buf[off])
			off += 1
		if (flags & 4) and off + 14 <= buf.size():
			var p3 := Vector3(float(_get_i16(buf, off)) / 100.0, float(_get_i16(buf, off + 2)) / 100.0, float(_get_i16(buf, off + 4)) / 100.0)
			var v3 := Vector3(float(_get_i16(buf, off + 6)) / 100.0, float(_get_i16(buf, off + 8)) / 100.0, float(_get_i16(buf, off + 10)) / 100.0)
			var yaw := float(_get_i16(buf, off + 12)) / 1000.0
			var b3 = _node_for_pid_3d(pid)
			if b3 and is_instance_valid(b3) and b3.has_method("apply_net_state"):
				b3.call("apply_net_state", p3, v3, yaw)
			off += 14
		if (flags & 8) and off + 4 <= buf.size():
			var p2 := Vector2(float(_get_i16(buf, off)) / 4.0, float(_get_i16(buf, off + 2)) / 4.0)
			var b2 = _node_for_pid_2d(pid)
			if b2 and is_instance_valid(b2) and not b2.is_multiplayer_authority():
				b2.global_position = p2
			off += 4
	if not hp_map.is_empty() or not score_map.is_empty() or state != GameManager.round_state or is3d != GameManager.is_3d_mode:
		GameManager.apply_round_snapshot({
			"state": state, "is_3d": is3d, "health": hp_map, "scores": score_map,
			"over": state == GameManager.ROUND_ENDED, "scores_changed": not score_map.is_empty(),
		})
	NetworkManager.is_game_started = true


func get_snapshot_stats() -> Dictionary:
	return _snap_stats.duplicate()


# ── Gloo Wall authority (NetBus: gloo_req / gloo_spawn / gloo_hit / gloo_break / gloo_state) ──
func _find_gloo_wall(id: int) -> Node:
	if id <= 0:
		return null
	for w in get_tree().get_nodes_in_group("glue_walls_3d"):
		if is_instance_valid(w) and int(w.get("wall_id")) == id:
			return w
	return null


func _alive_gloo_walls() -> Array:
	var out: Array = []
	for w in get_tree().get_nodes_in_group("glue_walls_3d"):
		if is_instance_valid(w) and w.get("_ending") != true:
			out.append(w)
	return out


func _serialize_gloo_walls() -> Array:
	var out: Array = []
	for w in _alive_gloo_walls():
		if w.has_method("serialize"):
			out.append(w.call("serialize"))
	return out


func _apply_gloo_wall_dict(d: Dictionary) -> void:
	var id := int(d.get("wall_id", 0))
	if id <= 0:
		return
	var w: Node = _find_gloo_wall(id)
	if w == null and env_3d:
		w = _GlueWallScript.new()
		w.name = "GlueWall"
		env_3d.add_child(w)
	if w and w.has_method("setup_wall"):
		w.call("setup_wall", id, int(d.get("owner_pid", d.get("owner_id", 2))),
			float(d.get("hp", 200.0)),
			float(d.get("life", 22.0)),
			int(d.get("crack_stage", 0)),
			d.get("pos", Vector3.ZERO) if d.get("pos", Vector3.ZERO) is Vector3 else Vector3.ZERO,
			float(d.get("yaw", 0.0)))


func _apply_gloo_state(walls: Array) -> void:
	var seen: Dictionary = {}
	for d in walls:
		if not (d is Dictionary):
			continue
		var id := int(d.get("wall_id", 0))
		if id <= 0:
			continue
		seen[id] = true
		_apply_gloo_wall_dict(d)
	for w in _alive_gloo_walls():
		if not seen.has(int(w.get("wall_id"))):
			w.call("shatter")


## Authority spawn: validates range/ground snap/obstruction/cooldown/3-wall cap.
func _authority_spawn_gloo(pid: int, pos: Vector3, yaw: float, exact_pos: bool = false, check_obstruction: bool = true) -> Node:
	if not NetworkManager or not NetworkManager.is_server_authority():
		return null
	if pid < 1 or pid > GameManager.MAX_PLAYERS:
		return null
	if NetworkManager.is_online and float(_gloo_cd.get(pid, 0.0)) > 0.0:
		return null
	var body := _node_for_pid_3d(pid)
	if body == null or not is_instance_valid(body):
		return null
	var origin: Vector3 = body.global_position
	var dir := Vector3(sin(yaw), 0.0, cos(yaw))
	if dir.length_squared() < 0.0001:
		dir = Vector3.FORWARD
	dir = dir.normalized()
	var gp: Vector3
	if exact_pos and pos != Vector3.ZERO and Vector2(pos.x - origin.x, pos.z - origin.z).length() <= 8.0:
		gp = Vector3(pos.x, 0.0, pos.z)
	else:
		var dist := clampf(Vector2(pos.x - origin.x, pos.z - origin.z).length(), 1.5, 6.0)
		gp = Vector3(origin.x + dir.x * dist, 0.0, origin.z + dir.z * dist)
	# Ground snap + arena clamp + obstruction shortening.
	gp.x = clampf(gp.x, -11.0, 11.0)
	gp.z = clampf(gp.z, -11.0, 11.0)
	var chest := origin + Vector3.UP * 1.0
	var to_gp := Vector3(gp.x - chest.x, 0.0, gp.z - chest.z)
	if check_obstruction and to_gp.length() > 0.2:
		var q := PhysicsRayQueryParameters3D.create(chest, chest + to_gp, 1, [body.get_rid()])
		var hit := env_3d.get_world_3d().direct_space_state.intersect_ray(q)
		if not hit.is_empty():
			var hp2: Vector3 = hit.get("position", chest + to_gp)
			gp = Vector3(clampf(hp2.x - dir.x * 0.2, -11.0, 11.0), 0.0, clampf(hp2.z - dir.z * 0.2, -11.0, 11.0))
	var excl: Array = [body.get_rid()]
	for aw in _alive_gloo_walls():
		var ab = aw.get("body")
		if ab != null and ab is StaticBody3D:
			excl.append((ab as StaticBody3D).get_rid())
	var down := PhysicsRayQueryParameters3D.create(gp + Vector3.UP * 3.0, gp + Vector3.DOWN * 5.0, 1, [])
	down.exclude = excl
	var dh := env_3d.get_world_3d().direct_space_state.intersect_ray(down)
	gp.y = float(dh.get("position", gp).y) if not dh.is_empty() else 0.0
	var alive := _alive_gloo_walls()
	alive.sort_custom(func(a, b): return int(a.get("born")) < int(b.get("born")))
	while alive.size() >= 3:
		var oldest = alive.pop_front()
		var oid := int(oldest.get("wall_id"))
		_gloo_broken_sent[oid] = true
		oldest.call("shatter")
		if NetworkManager.is_online:
			NetworkManager.send_to_clients("gloo_break", {"wall_id": oid})
	var w: Node = _GlueWallScript.new()
	w.name = "GlueWall"
	env_3d.add_child(w)
	var wid := _gloo_next_id
	_gloo_next_id += 1
	w.call("setup_wall", wid, pid, float(200.0), float(22.0), 0, gp, yaw)
	_gloo_known_ids[wid] = true
	_gloo_cd[pid] = 1.0
	if NetworkManager.is_online:
		NetworkManager.send_to_clients("gloo_spawn", w.call("serialize"))
	return w


func _authority_damage_wall(wall_id: int, amount: float) -> void:
	if not NetworkManager or not NetworkManager.is_server_authority():
		return
	if amount <= 0.0 or wall_id <= 0:
		return
	var w: Node = _find_gloo_wall(wall_id)
	if w == null or not w.has_method("damage_wall"):
		return
	w.call("damage_wall", amount)
	if w.get("_ending") == true or float(w.get("hp")) <= 0.0:
		_gloo_broken_sent[wall_id] = true
		_gloo_known_ids.erase(wall_id)
		if NetworkManager.is_online:
			NetworkManager.send_to_clients("gloo_break", {"wall_id": wall_id})
	elif NetworkManager.is_online:
		NetworkManager.send_to_clients("gloo_hit", {
			"wall_id": wall_id, "hp": float(w.get("hp")), "crack_stage": int(w.get("_crack_stage")),
		})


func _reconcile_gloo_auth() -> void:
	if not NetworkManager.is_online:
		return
	var current: Dictionary = {}
	for w in _alive_gloo_walls():
		var id := int(w.get("wall_id"))
		current[id] = true
		if not _gloo_known_ids.has(id):
			_gloo_known_ids[id] = true
			if w.has_method("serialize"):
				NetworkManager.send_to_clients("gloo_spawn", w.call("serialize"))
	for id in _gloo_known_ids.keys():
		if not current.has(int(id)) and not _gloo_broken_sent.has(int(id)):
			_gloo_broken_sent[int(id)] = true
			NetworkManager.send_to_clients("gloo_break", {"wall_id": int(id)})
	_gloo_known_ids = current
	_gloo_broken_sent.clear()


func _on_netbus_gloo_req(_t: String, payload: Dictionary, sender_peer: int, envelope: Dictionary) -> void:
	if not NetworkManager or not NetworkManager.is_server_authority():
		return
	var pid := int(payload.get("pid", int(envelope.get("pid", -1))))
	if pid < 1 or pid > GameManager.MAX_PLAYERS:
		return
	if NetworkManager.get_pid_for_peer(sender_peer) != pid:
		return
	var ts := int(payload.get("ts", 0))
	if ts > 0 and absi(Time.get_ticks_msec() - ts) > 6000:
		return
	var body := _node_for_pid_3d(pid)
	if body == null or not is_instance_valid(body):
		return
	var origin = payload.get("origin", Vector3.ZERO)
	if origin is Vector3 and (origin as Vector3).distance_to(body.global_position) > 12.0:
		return
	var yaw := float(payload.get("yaw", 0.0))
	var pitch := clampf(float(payload.get("pitch", -0.2)), -0.95, 0.45)
	var pos = payload.get("pos", Vector3.ZERO)
	if not (pos is Vector3) or (pos as Vector3) == Vector3.ZERO:
		var dist := clampf((pitch + 0.95) / 1.35 * (6.0 - 1.5) + 1.5, 1.5, 6.0)
		pos = body.global_position + Vector3(sin(yaw), 0.0, cos(yaw)) * dist
	_authority_spawn_gloo(pid, pos, yaw, true)


func _on_netbus_gloo_hit(_t: String, payload: Dictionary, _sender_peer: int, _env: Dictionary) -> void:
	if NetworkManager and NetworkManager.is_server_authority():
		return
	var w: Node = _find_gloo_wall(int(payload.get("wall_id", 0)))
	if w and w.has_method("apply_remote_hit"):
		w.call("apply_remote_hit", float(payload.get("hp", 0.0)), int(payload.get("crack_stage", 0)))


func _on_netbus_gloo_break(_t: String, payload: Dictionary, _sender_peer: int, _env: Dictionary) -> void:
	if NetworkManager and NetworkManager.is_server_authority():
		return
	var w: Node = _find_gloo_wall(int(payload.get("wall_id", 0)))
	if w and w.has_method("shatter"):
		w.call("shatter")


func _on_netbus_gloo_state(_t: String, payload: Dictionary, _sender_peer: int, _env: Dictionary) -> void:
	if NetworkManager and NetworkManager.is_server_authority():
		return
	var walls = payload.get("walls", [])
	if walls is Array:
		_apply_gloo_state(walls)


func _on_netbus_gloo_spawn(_t: String, payload: Dictionary, _sender_peer: int, _env: Dictionary) -> void:
	if NetworkManager and NetworkManager.is_server_authority():
		return
	if _spawned_3d.is_empty() and NetworkManager and NetworkManager.is_online:
		_start_game()
	if payload is Dictionary:
		_apply_gloo_wall_dict(payload)


func _on_netbus_bomb_explode(_t: String, payload: Dictionary, sender_peer: int, envelope: Dictionary) -> void:
	if not NetworkManager or not NetworkManager.is_server_authority():
		return
	var pid := int(payload.get("pid", int(envelope.get("pid", -1))))
	if NetworkManager.get_pid_for_peer(sender_peer) != pid:
		return
	var pos = payload.get("pos", Vector3.ZERO)
	if not (pos is Vector3):
		return
	for b in get_tree().get_nodes_in_group("sticky_bombs_3d"):
		if is_instance_valid(b) and (b as Node3D).global_position.distance_to(pos) <= 0.5:
			if int(b.get("owner_id")) == pid and b.has_method("_do_explode"):
				if NetworkManager.is_online:
					b.rpc("_rpc_net_explode")
				b.call("_do_explode", true)
				return
	_authority_bomb_explode(pos, pid)


func _authority_bomb_explode(pos: Vector3, pid: int) -> void:
	var space := env_3d.get_world_3d().direct_space_state
	var q := PhysicsShapeQueryParameters3D.new()
	var ss := SphereShape3D.new()
	ss.radius = 6.0
	q.shape = ss
	q.transform = Transform3D(Basis(), pos)
	for h in space.intersect_shape(q):
		var col = h.get("collider")
		if col == null or not (col is Node):
			continue
		var n := col as Node
		if n.get("is_idle_clone") == true:
			continue
		var tid := int(n.get("player_id")) if n.get("player_id") != null else 0
		if tid > 0 and tid != pid:
			var dist := pos.distance_to((n as Node3D).global_position)
			GameManager.apply_damage(tid, lerpf(75.0, 25.0, clampf(dist / 6.0, 0.0, 1.0)), pid, "bomb", pos)
	for w in _alive_gloo_walls():
		var wd: float = pos.distance_to((w as Node3D).global_position + Vector3(0.0, 1.2, 0.0))
		if wd <= 6.5:
			_authority_damage_wall(int(w.get("wall_id")), lerpf(150.0, 50.0, clampf(wd / 6.5, 0.0, 1.0)))


func _on_peer_left(pid: int, peer_id: int) -> void:
	call_deferred("_on_peer_left_deferred", pid, peer_id)


func _on_peer_left_deferred(pid: int, peer_id: int) -> void:
	_snap_cache.erase(peer_id)
	_snap_full_t.erase(peer_id)
	_slog("[NET] peer_left pid=%d peer=%d roster=%s" % [pid, peer_id, str(NetworkManager.get_roster())])
	if pid <= 0:
		return
	var b3 = _spawned_3d.get(pid)
	if b3 and is_instance_valid(b3):
		b3.queue_free()
	_spawned_3d.erase(pid)
	var b2 = _spawned_2d.get(pid)
	if b2 and is_instance_valid(b2):
		b2.queue_free()
	_spawned_2d.erase(pid)
	if GameManager:
		GameManager._health.erase(pid)
		GameManager._scores.erase(pid)
		GameManager._broadcast_round_state()
	if NetworkManager.is_server_authority() and not NetworkManager._local_bots.has(pid):
		GameManager.set_bot(pid, false)
		_setup_ai()
	_sync_roster_bodies()
	for w in _alive_gloo_walls():
		if int(w.get("owner_pid")) == pid:
			_gloo_broken_sent[int(w.get("wall_id"))] = true
			_gloo_known_ids.erase(int(w.get("wall_id")))
			if NetworkManager.is_online:
				NetworkManager.send_to_clients("gloo_break", {"wall_id": int(w.get("wall_id"))})
			w.call("shatter")


func _on_client_ready_for_sync(peer_id: int) -> void:
	if not NetworkManager or not NetworkManager.is_host: return
	_setup_network_authorities()
	NetworkManager.is_game_started = true
	_on_mode_changed(GameManager.is_3d_mode)
	var snap := _build_match_snapshot()
	if peer_id != 0:
		rpc_id(peer_id, "_rpc_sync_full_match_state", snap)
		NetworkManager.send_to_peer(peer_id, "gloo_state", {"walls": _serialize_gloo_walls()})
	else:
		NetworkManager.send_to_clients("match_snapshot", snap)
		NetworkManager.send_to_clients("gloo_state", {"walls": _serialize_gloo_walls()})


@rpc("authority", "call_remote", "reliable")
func _rpc_sync_full_match_state(snap: Dictionary) -> void:
	if _spawned_3d.is_empty() and NetworkManager.is_online:
		_start_game()
	apply_match_snapshot(snap)


## Late-join / roster-growth sync: spawn any missing bodies for newly registered
## PIDs without rebuilding the arena or dropping existing players.
func _sync_roster_bodies() -> void:
	if not env_3d or not is_instance_valid(env_3d) or not env_2d or not is_instance_valid(env_2d):
		return
	var roster := NetworkManager.get_roster()
	var count := maxi(roster.size(), 1)
	var wanted: Dictionary = {}
	for entry in roster:
		var wp := int(entry.get("pid", 0))
		if wp > 0:
			wanted[wp] = true
	for pid in _spawned_3d.keys():
		if not wanted.has(int(pid)):
			var old3 = _spawned_3d[int(pid)]
			if old3 and is_instance_valid(old3):
				old3.queue_free()
			_spawned_3d.erase(int(pid))
			if int(pid) == 1: p1_3d = null
			elif int(pid) == 2: p2_3d = null
	for pid in _spawned_2d.keys():
		if not wanted.has(int(pid)):
			var old2 = _spawned_2d[int(pid)]
			if old2 and is_instance_valid(old2):
				old2.queue_free()
			_spawned_2d.erase(int(pid))
			if int(pid) == 1: p1_2d = null
			elif int(pid) == 2: p2_2d = null
	var extra_idx := 0
	for entry in roster:
		var pid := int(entry.get("pid", 0))
		if pid <= 0:
			continue
		var col := _player_color(pid, extra_idx)
		if pid >= 3:
			extra_idx += 1
		if not _spawned_3d.has(pid) or not is_instance_valid(_spawned_3d[pid]):
			var b3 := _make_player_3d(pid, pid == 1, _spawn_pos_3d(pid, count), col)
			env_3d.add_child(b3)
			_spawned_3d[pid] = b3
			if pid == 1:
				p1_3d = b3
			elif pid == 2:
				p2_3d = b3
		if not _spawned_2d.has(pid) or not is_instance_valid(_spawned_2d[pid]):
			var p3 := _spawn_pos_3d(pid, count)
			var b2 := _make_player_2d(pid, pid == 2, Vector2(p3.x * 32.0, p3.z * 32.0), col)
			env_2d.add_child(b2)
			_add_2d_player_glow(b2, col)
			_spawned_2d[pid] = b2
			if pid == 1:
				p1_2d = b2
			elif pid == 2:
				p2_2d = b2
	_setup_network_authorities()
	var cam3d = env_3d.get_node_or_null("Camera3D")
	if cam3d and cam3d.has_method("set_targets"):
		var human3d: Node3D = _human_3d()
		var other3d: Node3D = p2_3d if human3d == p1_3d else p1_3d
		cam3d.set("target", human3d)
		cam3d.call("set_targets", [human3d, other3d])
	var cam2d = env_2d.get_node_or_null("Camera2D")
	if cam2d:
		cam2d.set("target", _human_2d())


func _on_roster_changed(_roster: Array) -> void:
	if GameManager:
		GameManager.ensure_roster()
	if not NetworkManager.is_online:
		return
	if NetworkManager.is_server_authority():
		if env_3d:
			call_deferred("_on_roster_changed_server")
		return
	if _spawned_3d.is_empty():
		call_deferred("_start_game")
	else:
		call_deferred("_on_roster_changed_client", _roster.duplicate())


func _on_roster_changed_client(roster: Array) -> void:
	if not NetworkManager or not NetworkManager.is_online or NetworkManager.is_server_authority():
		return
	var wanted: Dictionary = {}
	for entry in roster:
		var rp := int(entry.get("pid", 0))
		if rp > 0:
			wanted[rp] = true
	var removed: Array = []
	for pid in _spawned_3d.keys():
		if not wanted.has(int(pid)):
			removed.append(int(pid))
	for pid in removed:
		_on_peer_left(int(pid), 0)
	_sync_roster_bodies()


func _on_roster_changed_server() -> void:
	if not env_3d or not is_instance_valid(env_3d) or not NetworkManager or not NetworkManager.is_server_authority():
		return
	_sync_roster_bodies()
	if GameManager.ai_mode or GameManager.bot_pids.size() > 0:
		_setup_ai()
	if GameManager.round_state == GameManager.ROUND_LOBBY and (NetworkManager.get_roster().size() >= 2 or GameManager.bot_pids.size() > 0):
		GameManager.start_pre_game_countdown(3.0)
	else:
		GameManager._broadcast_round_state()


func _on_netbus_client_quit(_t: String, _payload: Dictionary, sender_peer: int, _env: Dictionary) -> void:
	if not NetworkManager or not NetworkManager.is_server_authority() or sender_peer <= 1:
		return
	if NetworkManager.get_pid_for_peer(sender_peer) <= 0:
		return
	_slog("[NET] client_quit peer=%d" % sender_peer)
	NetworkManager._on_peer_disconnected(sender_peer)


func _setup_network_authorities() -> void:
	for entry in NetworkManager.get_roster():
		var pid := int(entry.get("pid", 0))
		var peer_id := int(entry.get("peer_id", 1))
		if pid <= 0 or peer_id <= 0:
			continue
		var n3 := _node_for_pid_3d(pid)
		var n2 := _node_for_pid_2d(pid)
		if n3:
			n3.set_multiplayer_authority(peer_id)
		if n2:
			n2.set_multiplayer_authority(peer_id)

	var local_3d := _node_for_pid_3d(NetworkManager.local_pid())
	var local_2d := _node_for_pid_2d(NetworkManager.local_pid())

	if env_3d:
		var cam3d = env_3d.get_node_or_null("Camera3D")
		if cam3d:
			cam3d.set("target", local_3d)

	if env_2d:
		var cam2d = env_2d.get_node_or_null("Camera2D")
		if cam2d:
			cam2d.set("target", local_2d)


func _node_for_pid_3d(pid: int) -> Node:
	if _spawned_3d.has(pid):
		return _spawned_3d[pid]
	return p1_3d if pid == 1 else p2_3d


func _node_for_pid_2d(pid: int) -> Node:
	if _spawned_2d.has(pid):
		return _spawned_2d[pid]
	return p1_2d if pid == 1 else p2_2d


func _spawn_pos_3d(pid: int, count: int) -> Vector3:
	if pid == 1: return P1_3D_SPAWN
	if pid == 2: return P2_3D_SPAWN
	var extras := maxi(1, count - 2)
	var ang := TAU * float(pid - 3) / float(extras) + PI * 0.25
	return Vector3(cos(ang) * 9.5, 0.9, sin(ang) * 9.5)


func _player_color(pid: int, extra_idx: int) -> Color:
	if pid == 1: return Color(0.85, 0.15, 0.15)
	if pid == 2: return Color(0.20, 0.40, 0.95)
	return _extra_colors[extra_idx % _extra_colors.size()]


func _on_mode_changed(is_3d_mode: bool) -> void:
	# Map player positions between dimensions (Scale: 32 units = 1 meter).
	# Players near/in the Sky Arena (z < -22 m / y < -704 px) map to the Sky 2D Arena;
	# players in the Inner Arena map to the Inner 2D Arena.
	var roster_pids: Array = []
	for e in NetworkManager.get_roster():
		var rpid := int(e.get("pid", 0))
		if rpid > 0: roster_pids.append(rpid)
	if roster_pids.is_empty():
		roster_pids = [1, 2]
	for pid in roster_pids:
		var n3 = _node_for_pid_3d(pid)
		var n2 = _node_for_pid_2d(pid)
		if is_3d_mode:
			if n2 and n3:
				if n2.global_position.y < -704.0:
					n3.global_position = Vector3(
						clampf(n2.global_position.x / 32.0, -23.5, 23.5),
						4.9,
						clampf(n2.global_position.y / 32.0, -79.5, -32.5)
					)
				else:
					n3.global_position = Vector3(
						clampf(n2.global_position.x / 32.0, -11.5, 11.5),
						0.9,
						clampf(n2.global_position.y / 32.0, -11.5, 11.5)
					)
				# Carry 2D grapple momentum into 3D so a fast zip flings you into the arena.
				var v2: Vector2 = n2.velocity
				n3.velocity = Vector3(
					clampf(v2.x / 32.0, -12.0, 12.0),
					0.0,
					clampf(v2.y / 32.0, -12.0, 12.0)
				)
		else:
			if n3 and n2:
				if n3.global_position.z < -22.0:
					n2.global_position = Vector2(
						clampf(n3.global_position.x * 32.0, -752.0, 752.0),
						clampf(n3.global_position.z * 32.0, -2544.0, -1040.0)
					)
				else:
					n2.global_position = Vector2(
						clampf(n3.global_position.x * 32.0, -368.0, 368.0),
						clampf(n3.global_position.z * 32.0, -368.0, 368.0)
					)
				n2.velocity = Vector2.ZERO

	# Toggle environments

	if env_3d:
		env_3d.visible = is_3d_mode
		env_3d.process_mode = Node.PROCESS_MODE_INHERIT if is_3d_mode else Node.PROCESS_MODE_DISABLED
	if env_2d:
		env_2d.visible = not is_3d_mode
		env_2d.process_mode = Node.PROCESS_MODE_INHERIT if not is_3d_mode else Node.PROCESS_MODE_DISABLED

	# Keep 2D camera locked onto the exact same character (and arena) as 3D camera
	if not is_3d_mode and env_2d:
		var cam2d := env_2d.get_node_or_null("Camera2D") as Camera2D
		var cam3d := env_3d.get_node_or_null("Camera3D") if env_3d else null
		if cam2d:
			var target_2d: Node2D = null
			var t3d = cam3d.get("target") if cam3d else null
			if t3d == p1_3d:
				target_2d = p1_2d
			elif t3d == p2_3d:
				target_2d = p2_2d
			elif t3d != null and t3d.get("player_id") != null:
				target_2d = _node_for_pid_2d(int(t3d.get("player_id"))) as Node2D
			if target_2d == null:
				target_2d = _human_2d()
			if target_2d:
				cam2d.set("target", target_2d)
				cam2d.global_position = Vector2(0.0, -1792.0) if target_2d.global_position.y < -704.0 else Vector2.ZERO

	if is_3d_mode:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
		if _hud_crosshair:
			_hud_crosshair.visible = true
	else:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		if _hud_crosshair:
			_hud_crosshair.visible = false

	# 3D: Iron Man (AEGIS arsenal) hunts the Blue Iron Man (shield kit).
	# 2D: Blue wields the AEGIS 2D attack kit; Iron Man is the unarmed grappler.
	if hud:
		var p1_lbl := hud.find_child("P1Label", true, false) as Label
		if p1_lbl:
			p1_lbl.text = "P1 — IRON MAN" if is_3d_mode else "P1 — IRON MAN (GRAPPLE)"
		var p2_lbl := hud.find_child("P2Label", true, false) as Label
		if p2_lbl:
			p2_lbl.text = "P2 — BLUE IRON MAN · ANT-MAN" if is_3d_mode else "P2 — BLUE ASSASSIN (AEGIS KIT)"

# ====================================================================
# 3D ENVIRONMENT
# ====================================================================
func _build_3d_environment() -> void:
	env_3d = Node3D.new()
	env_3d.name = "Environment3D"
	add_child(env_3d)

	# === WORLD ENVIRONMENT (fog, glow, tonemap, ambient, SSAO, SSR) ===
	var we := WorldEnvironment.new()
	var env := Environment.new()

	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.02, 0.03, 0.06)

	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.10, 0.14, 0.24)
	env.ambient_light_energy = 0.5

	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_exposure = 1.15

	# Glow (bloom)
	env.glow_enabled = true
	env.glow_intensity = 0.85
	env.glow_bloom = 0.22
	env.glow_blend_mode = Environment.GLOW_BLEND_MODE_MIX

	# Screen Space Ambient Occlusion (SSAO) for contact shadows
	env.ssao_enabled = true
	env.ssao_radius = 1.2
	env.ssao_intensity = 2.0

	# Screen Space Reflections (SSR) — OFF: the 64-step SSR pass was the single
	# biggest GPU cost (laptop fan spin-up) for a barely visible effect on the
	# dark metallic floor. SSAO + glow keep the look.
	env.ssr_enabled = false
	# Extra reduction switches (diagnostics / weak iGPU): godot --path . -- --nossao | --noglow | --lowfx
	var __fx_args: PackedStringArray = OS.get_cmdline_user_args()
	if "--nossao" in __fx_args or "--lowfx" in __fx_args:
		env.ssao_enabled = false
	if "--noglow" in __fx_args or "--lowfx" in __fx_args:
		env.glow_enabled = false
	if "--lowfx" in __fx_args:
		get_viewport().scaling_3d_scale = 0.75

	# Fog (light enough so the distant Sky Arena remains clearly visible)
	env.fog_enabled = true
	env.fog_light_color = Color(0.04, 0.07, 0.14)
	env.fog_density = 0.004

	we.environment = env
	env_3d.add_child(we)

	# === LIGHTING ===
	# Key light — warm directional shadow caster
	var light := DirectionalLight3D.new()
	light.light_energy = 1.4
	light.light_color = Color(1.0, 0.94, 0.86)
	light.shadow_enabled = true
	light.shadow_blur = 1.2
	# Cheap shadows: one orthogonal split sized to the 24 m arena instead of the
	# default 4-split PSSM over 100 m, and a 2048 atlas instead of 4096.
	light.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	light.directional_shadow_max_distance = 120.0
	light.rotation_degrees = Vector3(-52, 38, 0)
	env_3d.add_child(light)
	RenderingServer.directional_shadow_atlas_set_size(1024, true)

	# Fill light — cool cyber cyan from opposite side
	var fill := DirectionalLight3D.new()
	fill.light_energy = 0.45
	fill.light_color = Color(0.35, 0.65, 1.0)
	fill.shadow_enabled = false
	fill.rotation_degrees = Vector3(-25, -140, 0)
	env_3d.add_child(fill)

	# Rim light — warm magenta rim highlight
	var rim_light := DirectionalLight3D.new()
	rim_light.light_energy = 0.35
	rim_light.light_color = Color(0.9, 0.3, 0.8)
	rim_light.shadow_enabled = false
	rim_light.rotation_degrees = Vector3(15, 60, 0)
	env_3d.add_child(rim_light)
	# Diagnostics / weak-GPU switches: --nofill drops the two extra directional
	# lights, --noshadow drops the key shadow map.
	var __fx2: PackedStringArray = OS.get_cmdline_user_args()
	if "--nofill" in __fx2:
		fill.visible = false
		rim_light.visible = false
	if "--noshadow" in __fx2:
		light.shadow_enabled = false

	# === FLOOR ===
	# Metallic dark floor with reflective specular quality
	var floor_mat := _mat_metallic(Color(0.08, 0.09, 0.13), 0.7, 0.25)
	_add_3d_box_mat(env_3d, Vector3(0, -0.5, 0), Vector3(24, 1, 24), floor_mat)

	# Floor grid lines — glowing cyan emissive grid strips
	var grid_mat := _mat_emissive(Color(0.12, 0.45, 0.85), 0.7)
	for i in range(-12, 13, 3):
		_add_3d_box_mat(env_3d, Vector3(float(i), 0.005, 0), Vector3(0.05, 0.01, 24.0), grid_mat)
		_add_3d_box_mat(env_3d, Vector3(0, 0.005, float(i)), Vector3(24.0, 0.01, 0.05), grid_mat)

	# === WALLS (outer) ===
	var wall_col := Color(0.12, 0.14, 0.20)
	var wall_mat := _mat_metallic(wall_col, 0.4, 0.45)
	_add_3d_box_mat(env_3d, Vector3(0, 2.5, -12.5), Vector3(25, 5, 1), wall_mat)
	_add_3d_box_mat(env_3d, Vector3(0, 2.5, 12.5),  Vector3(25, 5, 1), wall_mat)
	_add_3d_box_mat(env_3d, Vector3(-12.5, 2.5, 0),  Vector3(1, 5, 25), wall_mat)
	_add_3d_box_mat(env_3d, Vector3(12.5, 2.5, 0),   Vector3(1, 5, 25), wall_mat)

	# Wall neon trim
	var trim_red := _mat_emissive(Color(1.0, 0.2, 0.1), 1.6)
	var trim_blue := _mat_emissive(Color(0.15, 0.45, 1.0), 1.6)
	_add_3d_box_mat(env_3d, Vector3(0, 0.05, -12.0),  Vector3(24, 0.1, 0.1), trim_red)
	_add_3d_box_mat(env_3d, Vector3(0, 0.05, 12.0),   Vector3(24, 0.1, 0.1), trim_blue)
	_add_3d_box_mat(env_3d, Vector3(-12.0, 0.05, 0),   Vector3(0.1, 0.1, 24), trim_red)
	_add_3d_box_mat(env_3d, Vector3(12.0, 0.05, 0),    Vector3(0.1, 0.1, 24), trim_blue)

	# Wall top neon caps
	_add_3d_box_mat(env_3d, Vector3(0, 5.02, -12.5), Vector3(25, 0.06, 1.02), trim_red)
	_add_3d_box_mat(env_3d, Vector3(0, 5.02, 12.5),  Vector3(25, 0.06, 1.02), trim_blue)
	_add_3d_box_mat(env_3d, Vector3(-12.5, 5.02, 0), Vector3(1.02, 0.06, 25), trim_red)
	_add_3d_box_mat(env_3d, Vector3(12.5, 5.02, 0),  Vector3(1.02, 0.06, 25), trim_blue)

	# === INNER MAZE WALLS (dynamic: Z-shape for presets, user planes for CUSTOM) ===
	_inner_walls_3d = Node3D.new()
	_inner_walls_3d.name = "InnerWalls3D"
	env_3d.add_child(_inner_walls_3d)
	_rebuild_inner_walls_3d()

	# === SPAWN PADS / SAFE ZONES (Stylized multi-ring glowing platforms) ===
	_safe_zones.clear()
	_build_stylized_spawn_pad(env_3d, Vector3(-8, 0, 8), Color(1.0, 0.15, 0.1), 1)
	_build_stylized_spawn_pad(env_3d, Vector3(8, 0, -8), Color(0.15, 0.45, 1.0), 2)

	# === SECOND ARENA (Distant 48x48 m Sky Fortress — flight-only access) ===
	_build_sky_arena(env_3d)

	# === PLAYERS (spawn from NetworkManager.get_roster()) ===
	_spawned_3d.clear()
	var roster_3d := NetworkManager.get_roster()
	var extra_idx := 0
	for entry in roster_3d:
		var pid := int(entry.get("pid", 0))
		if pid <= 0:
			continue
		var col := _player_color(pid, extra_idx)
		if pid >= 3:
			extra_idx += 1
		var body := _make_player_3d(pid, pid == 1, _spawn_pos_3d(pid, roster_3d.size()), col)
		env_3d.add_child(body)
		_spawned_3d[pid] = body
		if pid == 1:
			p1_3d = body
		elif pid == 2:
			p2_3d = body

	# === CAMERA ===
	# Follows the human's 3D fighter — P1 by default, P2 in "vs AI (Human Blue)"
	# where the AI drives P1. V switches between P1/P2.
	var cam_script := load("res://Scripts/CameraController3D.gd") as GDScript
	var cam := Camera3D.new()
	cam.name = "Camera3D"
	cam.position = Vector3(0, 18, 12)
	cam.rotation_degrees = Vector3(-58, 0, 0)
	cam.set_script(cam_script)
	var human3d: Node3D = _human_3d()
	var other3d: Node3D = p2_3d if human3d == p1_3d else p1_3d
	cam.set("target", human3d)
	env_3d.add_child(cam)
	# Wire both players AFTER add_child so _ready has run and the node is live
	cam.call("set_targets", [human3d, other3d])
	if cam.has_method("reset_view"):
		cam.call("reset_view")


## Builds a larger, more complex 48x48 m Sky Arena separated by a ~20 m void gap
## from the inner 24x24 m arena. Reachable only by flying, and elevated (+4 m)
## with neon trims + corner beacons so it is clearly visible from the inner arena.
func _build_sky_arena(parent: Node3D) -> void:
	var c := Vector3(0.0, 4.0, -56.0)
	var half := 24.0
	var size := 48.0

	# Floor
	var floor_mat := _mat_metallic(Color(0.07, 0.08, 0.12), 0.7, 0.25)
	_add_3d_box_mat(parent, c + Vector3(0, -0.5, 0), Vector3(size, 1.0, size), floor_mat)

	# Glowing cyan floor grid (every 4 m)
	var grid_mat := _mat_emissive(Color(0.12, 0.55, 0.95), 0.85)
	for i in range(-24, 25, 4):
		_add_3d_box_mat(parent, c + Vector3(float(i), 0.005, 0), Vector3(0.06, 0.01, size), grid_mat)
		_add_3d_box_mat(parent, c + Vector3(0, 0.005, float(i)), Vector3(size, 0.01, 0.06), grid_mat)

	# Outer border walls (6 m high)
	var wall_mat := _mat_metallic(Color(0.11, 0.13, 0.20), 0.4, 0.45)
	_add_3d_box_mat(parent, c + Vector3(0, 3.0, -half - 0.5), Vector3(size + 1.0, 6.0, 1.0), wall_mat)
	_add_3d_box_mat(parent, c + Vector3(0, 3.0,  half + 0.5), Vector3(size + 1.0, 6.0, 1.0), wall_mat)
	_add_3d_box_mat(parent, c + Vector3(-half - 0.5, 3.0, 0), Vector3(1.0, 6.0, size + 1.0), wall_mat)
	_add_3d_box_mat(parent, c + Vector3( half + 0.5, 3.0, 0), Vector3(1.0, 6.0, size + 1.0), wall_mat)

	# Red & Blue neon base trims + top caps (matching inner arena)
	var trim_red := _mat_emissive(Color(1.0, 0.2, 0.1), 1.8)
	var trim_blue := _mat_emissive(Color(0.15, 0.45, 1.0), 1.8)
	_add_3d_box_mat(parent, c + Vector3(0, 0.05, -half), Vector3(size, 0.1, 0.12), trim_red)
	_add_3d_box_mat(parent, c + Vector3(0, 0.05,  half), Vector3(size, 0.1, 0.12), trim_blue)
	_add_3d_box_mat(parent, c + Vector3(-half, 0.05, 0), Vector3(0.12, 0.1, size), trim_red)
	_add_3d_box_mat(parent, c + Vector3( half, 0.05, 0), Vector3(0.12, 0.1, size), trim_blue)

	_add_3d_box_mat(parent, c + Vector3(0, 6.03, -half - 0.5), Vector3(size + 1.0, 0.08, 1.04), trim_red)
	_add_3d_box_mat(parent, c + Vector3(0, 6.03,  half + 0.5), Vector3(size + 1.0, 0.08, 1.04), trim_blue)
	_add_3d_box_mat(parent, c + Vector3(-half - 0.5, 6.03, 0), Vector3(1.04, 0.08, size + 1.0), trim_red)
	_add_3d_box_mat(parent, c + Vector3( half + 0.5, 6.03, 0), Vector3(1.04, 0.08, size + 1.0), trim_blue)

	# 4 Corner Beacon Towers (make the arena clearly visible from the inner arena)
	var edge_cyan := _mat_emissive(Color(0.2, 0.85, 1.0), 1.6)
	for sx in [-1.0, 1.0]:
		for sz in [-1.0, 1.0]:
			var tower_pos := c + Vector3(sx * (half - 0.5), 5.5, sz * (half - 0.5))
			_add_3d_box_mat(parent, tower_pos, Vector3(2.0, 11.0, 2.0), wall_mat)
			_add_3d_box_mat(parent, tower_pos + Vector3(0, 5.6, 0), Vector3(2.2, 0.3, 2.2), edge_cyan)

	# Central Elevated Citadel Platform (y = +3.0 above sky floor) + West/East Ramps
	var plat_mat := _mat_metallic(Color(0.10, 0.13, 0.20), 0.45, 0.4)
	_add_3d_box_mat(parent, c + Vector3(0, 2.8, 0), Vector3(12.0, 0.5, 12.0), plat_mat)
	_add_3d_box_mat(parent, c + Vector3(0, 3.08, -6.0), Vector3(12.0, 0.08, 0.12), edge_cyan)
	_add_3d_box_mat(parent, c + Vector3(0, 3.08,  6.0), Vector3(12.0, 0.08, 0.12), edge_cyan)
	_add_3d_box_mat(parent, c + Vector3(-6.0, 3.08, 0), Vector3(0.12, 0.08, 12.0), edge_cyan)
	_add_3d_box_mat(parent, c + Vector3( 6.0, 3.08, 0), Vector3(0.12, 0.08, 12.0), edge_cyan)

	for dir_x in [-1.0, 1.0]:
		var ramp := StaticBody3D.new()
		ramp.position = c + Vector3(dir_x * 10.5, 1.4, 0.0)
		ramp.rotation_degrees = Vector3(0.0, 0.0, -dir_x * 17.0)
		parent.add_child(ramp)
		var rshape := BoxShape3D.new()
		rshape.size = Vector3(10.0, 0.4, 4.0)
		var rcol := CollisionShape3D.new()
		rcol.shape = rshape
		ramp.add_child(rcol)
		var rmesh := BoxMesh.new()
		rmesh.size = rshape.size
		rmesh.material = plat_mat
		var rinst := MeshInstance3D.new()
		rinst.mesh = rmesh
		ramp.add_child(rinst)

	# 4 Quadrant L-Shaped Tactical Maze Walls + 4 Support Pillars
	var inner_mat := _mat_metallic(Color(0.09, 0.11, 0.17), 0.35, 0.5)
	for sx in [-1.0, 1.0]:
		for sz in [-1.0, 1.0]:
			_add_3d_box_mat(parent, c + Vector3(sx * 14.0, 2.0, sz * 15.0), Vector3(8.0, 4.0, 1.0), inner_mat)
			_add_3d_box_mat(parent, c + Vector3(sx * 14.0, 4.03, sz * 15.0), Vector3(8.0, 0.06, 1.04), edge_cyan)
			_add_3d_box_mat(parent, c + Vector3(sx * 17.5, 2.0, sz * 11.5), Vector3(1.0, 4.0, 8.0), inner_mat)
			_add_3d_box_mat(parent, c + Vector3(sx * 17.5, 4.03, sz * 11.5), Vector3(1.04, 0.06, 8.0), edge_cyan)
			_add_3d_box_mat(parent, c + Vector3(sx * 8.5, 2.5, sz * 8.5), Vector3(1.6, 5.0, 1.6), inner_mat)
			_add_3d_box_mat(parent, c + Vector3(sx * 8.5, 5.03, sz * 8.5), Vector3(1.68, 0.08, 1.68), edge_cyan)

	# Dynamic lights so the Sky Arena glows vividly from the inner arena
	_add_point_light_3d(parent, c + Vector3(0, 6.0, 0), Color(0.25, 0.75, 1.0), 2.4, 20.0)
	_add_point_light_3d(parent, c + Vector3(-16, 4.0, 16), Color(1.0, 0.3, 0.2), 2.0, 14.0)
	_add_point_light_3d(parent, c + Vector3(16, 4.0, -16), Color(0.2, 0.5, 1.0), 2.0, 14.0)

	# Sky Arena Safe Zones (Red SW, Blue NE)
	_build_stylized_spawn_pad(parent, c + Vector3(-18.0, 0.0, 18.0), Color(1.0, 0.15, 0.1), 1)
	_build_stylized_spawn_pad(parent, c + Vector3( 18.0, 0.0,-18.0), Color(0.15, 0.45, 1.0), 2)

	# Drivable Green Crane Truck in the Sky Arena (moved from first arena; skip with --noveh)
	if not ("--noveh" in OS.get_cmdline_user_args()):
		_spawn_col_vehicle(parent, c + Vector3(0.0, 0.0, -14.0))




func _add_3d_box(parent: Node3D, pos: Vector3, sz: Vector3, col: Color) -> void:
	var body := StaticBody3D.new()
	body.position = pos
	parent.add_child(body)

	var shape := BoxShape3D.new()
	shape.size = sz
	var col_shape := CollisionShape3D.new()
	col_shape.shape = shape
	body.add_child(col_shape)

	var mat := StandardMaterial3D.new()
	mat.albedo_color = col
	var mesh := BoxMesh.new()
	mesh.size = sz
	mesh.material = mat
	var mesh_inst := MeshInstance3D.new()
	mesh_inst.mesh = mesh
	body.add_child(mesh_inst)


func _add_3d_box_mat(parent: Node3D, pos: Vector3, sz: Vector3, mat: StandardMaterial3D) -> void:
	var body := StaticBody3D.new()
	body.position = pos
	parent.add_child(body)

	var shape := BoxShape3D.new()
	shape.size = sz
	var col_shape := CollisionShape3D.new()
	col_shape.shape = shape
	body.add_child(col_shape)

	var mesh := BoxMesh.new()
	mesh.size = sz
	mesh.material = mat
	var mesh_inst := MeshInstance3D.new()
	mesh_inst.mesh = mesh
	body.add_child(mesh_inst)


func _mat_metallic(col: Color, metallic: float, roughness: float) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = col
	m.metallic = metallic
	m.roughness = roughness
	return m


func _mat_emissive(col: Color, energy: float) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = col
	m.emission_enabled = true
	m.emission = col
	m.emission_energy_multiplier = energy
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	return m


func _add_point_light_3d(parent: Node3D, pos: Vector3, col: Color, energy: float, range_dist: float) -> void:
	var pl := OmniLight3D.new()
	pl.position = pos
	pl.light_color = col
	pl.light_energy = energy
	pl.omni_range = range_dist
	# No cube shadow maps: every shadowed OmniLight3D re-renders the whole scene
	# 6 times per frame. The coloured pools of light are the look, not the shadows.
	pl.shadow_enabled = false
	parent.add_child(pl)


var _safe_zones: Array[Dictionary] = []
var _safe_zone_t: float = 0.0


func _tick_safe_zones(delta: float) -> void:
	if _safe_zones.is_empty() or not GameManager or not GameManager.is_3d_mode:
		return
	var do_dmg := false
	_safe_zone_t += delta
	if _safe_zone_t >= 0.5:
		_safe_zone_t = 0.0
		do_dmg = true
	var can_apply := not NetworkManager.is_online or NetworkManager.is_host
	for pair in [[1, p1_3d], [2, p2_3d]]:
		var pid: int = pair[0]
		var body: CharacterBody3D = pair[1]
		if body == null or not is_instance_valid(body) or bool(body.get("_is_dead")):
			continue
		var in_own := false
		var in_enemy := false
		var ep: Vector3 = Vector3.ZERO
		var bp := body.global_position
		for z in _safe_zones:
			var zp: Vector3 = z["pos"]
			var h: float = float(z["half"])
			if absf(bp.x - zp.x) <= h and absf(bp.z - zp.z) <= h and bp.y >= zp.y - 0.5 and bp.y <= zp.y + 3.2:
				if int(z["owner_id"]) == pid:
					in_own = true
				else:
					in_enemy = true
					ep = zp
		body.set_meta("in_own_safe_zone", in_own)
		if do_dmg and can_apply and in_enemy:
			GameManager.apply_damage(pid, 6.0, ep, "zone")


func _build_stylized_spawn_pad(parent: Node3D, pos: Vector3, team_col: Color, owner_id: int = 0) -> void:
	var pad_node := Node3D.new()
	pad_node.position = pos
	parent.add_child(pad_node)
	if owner_id > 0:
		_safe_zones.append({"owner_id": owner_id, "pos": pos, "half": 1.85})
		var lbl := Label3D.new()
		lbl.text = "RED SAFE ZONE" if owner_id == 1 else "BLUE SAFE ZONE"
		lbl.position = Vector3(0.0, 2.3, 0.0)
		lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		lbl.font_size = 28
		lbl.modulate = team_col.lightened(0.25)
		pad_node.add_child(lbl)

	# Base metallic platform
	var base_mat := _mat_metallic(Color(0.12, 0.14, 0.2), 0.8, 0.2)
	_add_3d_box_mat(pad_node, Vector3(0, 0.02, 0), Vector3(3.2, 0.04, 3.2), base_mat)

	# Outer glowing ring trim
	var ring_mat := _mat_emissive(team_col, 1.8)
	_add_3d_box_mat(pad_node, Vector3(0, 0.03, -1.5), Vector3(3.2, 0.02, 0.1), ring_mat)
	_add_3d_box_mat(pad_node, Vector3(0, 0.03, 1.5),  Vector3(3.2, 0.02, 0.1), ring_mat)
	_add_3d_box_mat(pad_node, Vector3(-1.5, 0.03, 0), Vector3(0.1, 0.02, 3.2), ring_mat)
	_add_3d_box_mat(pad_node, Vector3(1.5, 0.03, 0),  Vector3(0.1, 0.02, 3.2), ring_mat)

	# Inner glowing emblem core
	var core_mat := _mat_emissive(team_col.lightened(0.2), 2.2)
	_add_3d_box_mat(pad_node, Vector3(0, 0.04, 0), Vector3(1.2, 0.02, 1.2), core_mat)

	# Vertical beacon light
	var light := OmniLight3D.new()
	light.position = Vector3(0, 0.8, 0)
	light.light_color = team_col
	light.light_energy = 2.2
	light.omni_range = 4.5
	pad_node.add_child(light)


func _make_player_3d(pid: int, hunter: bool, pos: Vector3, col: Color) -> CharacterBody3D:
	var script := load("res://Scripts/Player3D.gd") as GDScript
	var player := CharacterBody3D.new()
	player.name = "Player%d_3D" % pid
	player.position = pos
	player.set_script(script)
	player.set("player_id", pid)
	player.set("is_hunter", hunter)
	
	player.collision_layer = 2
	player.collision_mask = 3
	player.add_to_group("p%d_body_3d" % pid)

	var cap_shape := CapsuleShape3D.new()
	cap_shape.radius = 0.25
	cap_shape.height = 1.8
	var cs := CollisionShape3D.new()
	cs.shape = cap_shape
	# Capsule origin is at center. Height=1.8 means half=0.9.
	# Position at 0.9 puts the bottom of the capsule exactly at Y=0 (the floor).
	cs.position = Vector3(0, 0.9, 0)
	player.add_child(cs)

	# The visible body is a procedural humanoid rig built by Player3D.gd itself
	# (see _build_rig) — no placeholder mesh needed here.
	return player

# ====================================================================
# 2D ENVIRONMENT
# ====================================================================
func _build_2d_environment() -> void:
	env_2d = Node2D.new()
	env_2d.name = "Environment2D"
	add_child(env_2d)

	# --- 2D IS THE TOP-DOWN SHADOW OF THE 3D ARENA ---------------------------
	# Projection: 32 px = 1 m, 3D x -> 2D x, 3D z -> 2D y (height is dropped).
	# 3D floor is 24 x 24 m (x,z in ±12) => interior [-384, 384].
	# 3D outer walls are 25 x 1 m slabs centred on ±12.5 m => 800 x 32 px slabs
	# centred on ±400. Inner walls A/B/C are the same three boxes as in 3D.

	# Backdrop
	var bg_box := ColorRect.new()
	bg_box.size = Vector2(1600, 1200)
	bg_box.position = Vector2(-800, -600)
	bg_box.color = Color(0.02, 0.03, 0.07)
	env_2d.add_child(bg_box)

	# Floor grid: same 3 m (96 px) spacing as the 3D floor glyph strips.
	var grid_col := Color(0.12, 0.45, 0.85, 0.35)
	for i in range(-12, 13, 3):
		var g: float = float(i) * 32.0
		var vline := ColorRect.new()
		vline.size = Vector2(2, 768)
		vline.position = Vector2(g - 1.0, -384.0)
		vline.color = grid_col
		env_2d.add_child(vline)
		var hline := ColorRect.new()
		hline.size = Vector2(768, 2)
		hline.position = Vector2(-384.0, g - 1.0)
		hline.color = grid_col
		env_2d.add_child(hline)

	# Spawn pads: shadows of the 3D pads at (-8, 8) and (8, -8).
	_build_2d_spawn_pad(env_2d, Vector2(-256.0, 256.0), Color(1.0, 0.15, 0.1))
	_build_2d_spawn_pad(env_2d, Vector2(256.0, -256.0), Color(0.15, 0.45, 1.0))

	# Walls — same boxes and colours as the 3D build.
	var wall_col   := Color(0.10, 0.12, 0.18)   # 3D inner_mat
	var outer_col  := Color(0.12, 0.14, 0.20)   # 3D wall_mat
	var trim_red   := Color(1.0, 0.2, 0.1)      # 3D trim_red  (-Z and -X walls)
	var trim_blue  := Color(0.15, 0.45, 1.0)    # 3D trim_blue (+Z and +X walls)
	var inner_edge := Color(0.2, 0.7, 1.0)      # 3D inner wall top-edge glow

	# Outer walls — 25 x 1 m slabs at z = ±12.5 and x = ±12.5
	_add_2d_wall_neon(env_2d, Vector2(0, -400),  Vector2(800, 32), outer_col, trim_red)    # north (z = -12)
	_add_2d_wall_neon(env_2d, Vector2(0, 400),   Vector2(800, 32), outer_col, trim_blue)   # south (z = +12)
	_add_2d_wall_neon(env_2d, Vector2(-400, 0),  Vector2(32, 800), outer_col, trim_red)    # west  (x = -12)
	_add_2d_wall_neon(env_2d, Vector2(400, 0),   Vector2(32, 800), outer_col, trim_blue)   # east  (x = +12)

	# Inner maze walls (dynamic: Z-shape for presets, user planes for CUSTOM)
	_inner_walls_2d = Node2D.new()
	_inner_walls_2d.name = "InnerWalls2D"
	env_2d.add_child(_inner_walls_2d)
	_rebuild_inner_walls_2d()

	# Second 2D Arena — top-down shadow of the 48x48 m Sky Arena at (0, -1792)
	_build_sky_2d_arena(env_2d)

	# --- Players (spawn from NetworkManager.get_roster()) ---
	_spawned_2d.clear()
	var roster_2d := NetworkManager.get_roster()
	var extra_idx2 := 0
	for entry in roster_2d:
		var pid := int(entry.get("pid", 0))
		if pid <= 0:
			continue
		var col := _player_color(pid, extra_idx2)
		if pid >= 3:
			extra_idx2 += 1
		var p3 := _spawn_pos_3d(pid, roster_2d.size())
		var body := _make_player_2d(pid, pid == 2, Vector2(p3.x * 32.0, p3.z * 32.0), col)
		env_2d.add_child(body)
		_add_2d_player_glow(body, col)
		_spawned_2d[pid] = body
		if pid == 1:
			p1_2d = body
		elif pid == 2:
			p2_2d = body

	# --- 2D Camera ---
	var cam2d_script := load("res://Scripts/CameraController2D.gd") as GDScript
	var cam2d := Camera2D.new()
	cam2d.name = "Camera2D"
	cam2d.zoom = Vector2(0.95, 0.95)
	cam2d.set_script(cam2d_script)
	cam2d.set("target", _human_2d())
	env_2d.add_child(cam2d)


## 2D shadow of Main._build_stylized_spawn_pad(): 3.2 x 3.2 m base plate, 0.1 m
## ring trim at ±1.5 m, 1.2 x 1.2 m emblem core, plus a beacon glow.
func _build_2d_spawn_pad(parent: Node2D, pos: Vector2, team_col: Color) -> void:
	var pad := Node2D.new()
	pad.name = "SpawnPad2D"
	pad.position = pos
	parent.add_child(pad)

	var base := ColorRect.new()
	base.size = Vector2(102.4, 102.4)
	base.position = -base.size * 0.5
	base.color = Color(0.12, 0.14, 0.2)
	pad.add_child(base)

	for strip in [
			[Vector2(-51.2, -48.0 - 1.6), Vector2(102.4, 3.2)],
			[Vector2(-51.2,  48.0 - 1.6), Vector2(102.4, 3.2)],
			[Vector2(-48.0 - 1.6, -51.2), Vector2(3.2, 102.4)],
			[Vector2( 48.0 - 1.6, -51.2), Vector2(3.2, 102.4)]]:
		var r := ColorRect.new()
		r.position = strip[0]
		r.size = strip[1]
		r.color = team_col
		pad.add_child(r)

	var core := ColorRect.new()
	core.size = Vector2(38.4, 38.4)
	core.position = -core.size * 0.5
	core.color = team_col.lightened(0.2)
	pad.add_child(core)

	var glow := PointLight2D.new()
	glow.color = team_col
	glow.energy = 1.0
	glow.texture = _generate_radial_gradient_texture()
	glow.texture_scale = 1.2
	pad.add_child(glow)


## 2D projection (32 px = 1 m) of the 48x48 m Sky Arena centered at (0, 4, -56).
## Center in 2D = (0, -1792), interior = [-768, 768] x [-2560, -1024].
func _build_sky_2d_arena(parent: Node2D) -> void:
	var c := Vector2(0.0, -1792.0)
	var half := 768.0
	var size := 1536.0

	var bg := ColorRect.new()
	bg.size = Vector2(2400.0, 2200.0)
	bg.position = c - Vector2(1200.0, 1100.0)
	bg.color = Color(0.02, 0.03, 0.07)
	parent.add_child(bg)

	# 4 m (128 px) cyan floor grid
	var grid_col := Color(0.12, 0.55, 0.95, 0.35)
	for i in range(-24, 25, 4):
		var g: float = float(i) * 32.0
		var vline := ColorRect.new()
		vline.size = Vector2(2.0, size)
		vline.position = c + Vector2(g - 1.0, -half)
		vline.color = grid_col
		parent.add_child(vline)
		var hline := ColorRect.new()
		hline.size = Vector2(size, 2.0)
		hline.position = c + Vector2(-half, g - 1.0)
		hline.color = grid_col
		parent.add_child(hline)

	var wall_col   := Color(0.09, 0.11, 0.17)
	var outer_col  := Color(0.11, 0.13, 0.20)
	var trim_red   := Color(1.0, 0.2, 0.1)
	var trim_blue  := Color(0.15, 0.45, 1.0)
	var edge_cyan  := Color(0.2, 0.85, 1.0)

	# Outer border walls
	_add_2d_wall_neon(parent, c + Vector2(0, -half - 16.0), Vector2(size + 32.0, 32.0), outer_col, trim_red)
	_add_2d_wall_neon(parent, c + Vector2(0,  half + 16.0), Vector2(size + 32.0, 32.0), outer_col, trim_blue)
	_add_2d_wall_neon(parent, c + Vector2(-half - 16.0, 0), Vector2(32.0, size + 32.0), outer_col, trim_red)
	_add_2d_wall_neon(parent, c + Vector2( half + 16.0, 0), Vector2(32.0, size + 32.0), outer_col, trim_blue)

	# 4 Corner beacon towers + 4 quadrant L-walls + 4 support pillars
	for sx in [-1.0, 1.0]:
		for sz in [-1.0, 1.0]:
			_add_2d_wall_neon(parent, c + Vector2(sx * (half - 16.0), sz * (half - 16.0)), Vector2(64.0, 64.0), outer_col, edge_cyan)
			_add_2d_wall_neon(parent, c + Vector2(sx * 448.0, sz * 480.0), Vector2(256.0, 32.0), wall_col, edge_cyan)
			_add_2d_wall_neon(parent, c + Vector2(sx * 560.0, sz * 368.0), Vector2(32.0, 256.0), wall_col, edge_cyan)
			_add_2d_wall_neon(parent, c + Vector2(sx * 272.0, sz * 272.0), Vector2(51.2, 51.2), wall_col, edge_cyan)

	# Central citadel visual marker (open floor / non-blocking outline)
	var cit_col := Color(0.2, 0.85, 1.0, 0.45)
	for strip in [
			[c + Vector2(-192.0, -192.0), Vector2(384.0, 4.0)],
			[c + Vector2(-192.0,  188.0), Vector2(384.0, 4.0)],
			[c + Vector2(-192.0, -192.0), Vector2(4.0, 384.0)],
			[c + Vector2( 188.0, -192.0), Vector2(4.0, 384.0)]]:
		var cr := ColorRect.new()
		cr.position = strip[0]
		cr.size = strip[1]
		cr.color = cit_col
		parent.add_child(cr)


func _add_2d_wall_neon(parent: Node2D, pos: Vector2, sz: Vector2, col: Color, neon_col: Color) -> void:
	var body := StaticBody2D.new()
	body.position = pos
	parent.add_child(body)

	var rect_shape := RectangleShape2D.new()
	rect_shape.size = sz
	var cs := CollisionShape2D.new()
	cs.shape = rect_shape
	body.add_child(cs)

	# Main wall block
	var vis := ColorRect.new()
	vis.size = sz
	vis.position = -sz * 0.5
	vis.color = col
	body.add_child(vis)

	# Outer glowing neon border lines
	var border := ReferenceRect.new()
	border.size = sz
	border.position = -sz * 0.5
	border.border_color = neon_col
	border.border_width = 2.0
	border.editor_only = false
	body.add_child(border)


func _add_2d_player_glow(parent: Node2D, glow_col: Color) -> void:
	var glow := PointLight2D.new()
	glow.name = "GlowLight"
	glow.color = glow_col
	glow.energy = 1.4
	glow.texture = _generate_radial_gradient_texture()
	glow.texture_scale = 1.5
	parent.add_child(glow)


func _generate_radial_gradient_texture() -> GradientTexture2D:
	var tex := GradientTexture2D.new()
	var grad := Gradient.new()
	grad.set_color(0, Color(1, 1, 1, 1))
	grad.set_color(1, Color(1, 1, 1, 0))
	tex.gradient = grad
	tex.fill = GradientTexture2D.FILL_RADIAL
	tex.fill_from = Vector2(0.5, 0.5)
	tex.fill_to = Vector2(0.5, 0.0)
	tex.width = 128
	tex.height = 128
	return tex


func _make_player_2d(pid: int, assassin: bool, pos: Vector2, col: Color) -> CharacterBody2D:
	var script := load("res://Scripts/WallWalkingPlayer2D.gd") as GDScript
	var player := CharacterBody2D.new()
	player.name = "Player%d_2D" % pid
	player.position = pos
	player.set_script(script)
	player.set("player_id", pid)
	player.set("is_assassin", assassin)
	
	# Put players on layer 2 and collide with the arena walls (1) ONLY.
	# 2D fighters must not be solid to each other: a body-to-body lock (human
	# pushing into the AI / the AI walking straight into the human) froze both
	# 32 px apart for seconds at a time — godot2026-12-25T11.19.05.log.
	# WeaponFactory2D hit-scans still hit the enemy: they cast on mask 3 and
	# the enemy body stays on layer 2.
	player.collision_layer = 2
	player.collision_mask = 1

	var rect_shape := RectangleShape2D.new()
	rect_shape.size = Vector2(32, 60)
	var cs := CollisionShape2D.new()
	cs.shape = rect_shape
	player.add_child(cs)

	var vis := ColorRect.new()
	vis.size = Vector2(32, 60)
	vis.position = Vector2(-16, -30)
	vis.color = col
	player.add_child(vis)

	return player


# ====================================================================
# HUD
# ====================================================================
func _build_hud() -> void:
	var hud_script := load("res://Scripts/HUD.gd") as GDScript
	hud = CanvasLayer.new()
	hud.name = "HUD"
	hud.set_script(hud_script)
	add_child(hud)

	# Flash overlay (full screen, transparent)
	var flash := ColorRect.new()
	flash.name = "Flash"
	flash.anchor_right = 1.0
	flash.anchor_bottom = 1.0
	flash.color = Color(1, 0, 0, 0)
	flash.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud.add_child(flash)

	# Crosshair for 3D Mode
	_hud_crosshair = ColorRect.new()
	_hud_crosshair.name = "Crosshair"
	_hud_crosshair.size = Vector2(4, 4)
	_hud_crosshair.set_anchors_preset(Control.PRESET_CENTER)
	_hud_crosshair.color = Color(1, 1, 1, 0.8)
	_hud_crosshair.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud.add_child(_hud_crosshair)

	# Hit marker (Free Fire style ✕ that pops when a shot connects)
	var hitmarker := Label.new()
	hitmarker.name = "HitMarker"
	hitmarker.text = "✕"
	hitmarker.add_theme_font_size_override("font_size", 44)
	hitmarker.add_theme_color_override("font_color", Color(1, 1, 1, 0.95))
	hitmarker.set_anchors_preset(Control.PRESET_CENTER)
	hitmarker.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hitmarker.visible = false
	hud.add_child(hitmarker)

	# Health Bar Styles (Glassmorphism & Sci-Fi Borders)
	var bg_style := StyleBoxFlat.new()
	bg_style.bg_color = Color(0.06, 0.08, 0.14, 0.85)
	bg_style.border_width_left = 2; bg_style.border_width_right = 2
	bg_style.border_width_top = 2; bg_style.border_width_bottom = 2
	bg_style.border_color = Color(0.2, 0.35, 0.6, 0.5)
	bg_style.corner_radius_top_left = 6; bg_style.corner_radius_top_right = 6
	bg_style.corner_radius_bottom_left = 6; bg_style.corner_radius_bottom_right = 6

	var p1_fill := StyleBoxFlat.new()
	p1_fill.bg_color = Color(0.95, 0.2, 0.15)
	p1_fill.border_width_right = 3
	p1_fill.border_color = Color(1.0, 0.7, 0.2)
	p1_fill.corner_radius_top_left = 6; p1_fill.corner_radius_bottom_left = 6

	var p2_fill := StyleBoxFlat.new()
	p2_fill.bg_color = Color(0.15, 0.5, 1.0)
	p2_fill.border_width_right = 3
	p2_fill.border_color = Color(0.4, 0.9, 1.0)
	p2_fill.corner_radius_top_left = 6; p2_fill.corner_radius_bottom_left = 6

	# P1 Health Container (Left Top)
	var p1_bar := ProgressBar.new()
	p1_bar.name = "P1Bar"
	p1_bar.set_anchors_preset(Control.PRESET_TOP_LEFT)
	p1_bar.position = Vector2(24, 20)
	p1_bar.size = Vector2(320, 26)
	p1_bar.max_value = 100.0
	p1_bar.value = 100.0
	p1_bar.show_percentage = true
	p1_bar.add_theme_stylebox_override("background", bg_style)
	p1_bar.add_theme_stylebox_override("fill", p1_fill)
	hud.add_child(p1_bar)

	var p1_label := Label.new()
	p1_label.name = "P1Label"
	p1_label.text = "P1 — IRON MAN"
	p1_label.set_anchors_preset(Control.PRESET_TOP_LEFT)
	p1_label.position = Vector2(24, 50)
	p1_label.add_theme_color_override("font_color", Color(1.0, 0.45, 0.4))
	p1_label.add_theme_font_size_override("font_size", 14)
	hud.add_child(p1_label)

	# P2 Health Container (Right Top)
	var p2_bar := ProgressBar.new()
	p2_bar.name = "P2Bar"
	p2_bar.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	p2_bar.position = Vector2(-344, 20)
	p2_bar.size = Vector2(320, 26)
	p2_bar.max_value = 100.0
	p2_bar.value = 100.0
	p2_bar.show_percentage = true
	p2_bar.add_theme_stylebox_override("background", bg_style)
	p2_bar.add_theme_stylebox_override("fill", p2_fill)
	hud.add_child(p2_bar)

	var p2_label := Label.new()
	p2_label.name = "P2Label"
	p2_label.text = "P2 — BLUE ASSASSIN"
	p2_label.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	p2_label.position = Vector2(-344, 50)
	p2_label.size = Vector2(320, 24)
	p2_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	p2_label.add_theme_color_override("font_color", Color(0.4, 0.75, 1.0))
	p2_label.add_theme_font_size_override("font_size", 14)
	hud.add_child(p2_label)

	# Mode Panel & Banner Container (Center Top)
	var mode_panel := PanelContainer.new()
	mode_panel.name = "ModePanel"
	mode_panel.set_anchors_preset(Control.PRESET_CENTER_TOP)
	mode_panel.position = Vector2(-280, 16)
	mode_panel.size = Vector2(560, 48)

	var banner_style := StyleBoxFlat.new()
	banner_style.bg_color = Color(0.05, 0.07, 0.14, 0.9)
	banner_style.border_width_left = 2; banner_style.border_width_right = 2
	banner_style.border_width_top = 2; banner_style.border_width_bottom = 2
	banner_style.border_color = Color(0.2, 0.6, 1.0, 0.8)
	banner_style.corner_radius_top_left = 10; banner_style.corner_radius_top_right = 10
	banner_style.corner_radius_bottom_left = 10; banner_style.corner_radius_bottom_right = 10
	mode_panel.add_theme_stylebox_override("panel", banner_style)
	hud.add_child(mode_panel)

	var mode_label := Label.new()
	mode_label.name = "ModeLabel"
	mode_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	mode_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	mode_label.add_theme_font_size_override("font_size", 18)
	mode_label.add_theme_color_override("font_color", Color(0.95, 0.95, 1.0))
	mode_label.text = "STATE A — 3D GROUND-WALK"
	mode_panel.add_child(mode_label)

	# Winner Label (center, hidden)
	var winner_label := Label.new()
	winner_label.name = "WinnerLabel"
	winner_label.visible = false
	winner_label.set_anchors_preset(Control.PRESET_CENTER)
	winner_label.position = Vector2(-500, -100)
	winner_label.size = Vector2(1000, 200)
	winner_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	winner_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	winner_label.add_theme_font_size_override("font_size", 80)
	winner_label.text = "PLAYER X WINS!"
	hud.add_child(winner_label)

	# Weapon Pop-up (GTA 5 / Free Fire style gun name banner)
	var pop_panel := PanelContainer.new()
	pop_panel.name = "WeaponPopup"
	pop_panel.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	pop_panel.position = Vector2(-320, -110)
	pop_panel.size = Vector2(280, 65)
	pop_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	pop_panel.visible = false

	var pop_style := StyleBoxFlat.new()
	pop_style.bg_color = Color(0.06, 0.07, 0.1, 0.88)
	pop_style.border_width_left = 4
	pop_style.border_width_top = 1
	pop_style.border_width_right = 1
	pop_style.border_width_bottom = 1
	pop_style.border_color = Color(1.0, 0.7, 0.15, 0.9)
	pop_style.corner_radius_top_left = 6
	pop_style.corner_radius_bottom_left = 6
	pop_style.corner_radius_top_right = 6
	pop_style.corner_radius_bottom_right = 6
	pop_panel.add_theme_stylebox_override("panel", pop_style)

	var pop_margin := MarginContainer.new()
	pop_margin.add_theme_constant_override("margin_left", 12)
	pop_margin.add_theme_constant_override("margin_top", 6)
	pop_margin.add_theme_constant_override("margin_right", 12)
	pop_margin.add_theme_constant_override("margin_bottom", 6)
	pop_panel.add_child(pop_margin)

	var pop_vbox := VBoxContainer.new()
	pop_vbox.alignment = BoxContainer.ALIGNMENT_CENTER
	pop_vbox.add_theme_constant_override("separation", 1)
	pop_margin.add_child(pop_vbox)

	var pop_subtitle := Label.new()
	pop_subtitle.text = "EQUIPPED WEAPON"
	pop_subtitle.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	pop_subtitle.add_theme_font_size_override("font_size", 11)
	pop_subtitle.add_theme_color_override("font_color", Color(1.0, 0.7, 0.2, 0.85))
	pop_vbox.add_child(pop_subtitle)

	var pop_title := Label.new()
	pop_title.name = "Title"
	pop_title.text = "PISTOL"
	pop_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	pop_title.add_theme_font_size_override("font_size", 18)
	pop_title.add_theme_color_override("font_color", Color(1.0, 1.0, 1.0, 1.0))
	pop_vbox.add_child(pop_title)

	hud.add_child(pop_panel)

	# Wire the HUD exports
	hud.set("p1_bar", p1_bar)
	hud.set("p2_bar", p2_bar)
	hud.set("mode_label", mode_label)
	hud.set("winner_label", winner_label)
	hud.set("flash", flash)
	hud.set("hitmarker", hitmarker)
	hud.set("weapon_popup", pop_panel)
	
	# Build the key-help overlay (Shift + ?)
	var help_panel := _build_help_overlay()
	hud.add_child(help_panel)
	hud.call("set_help_panel", help_panel)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_R and event.ctrl_pressed:
			if GameManager:
				GameManager.restart()
			else:
				get_tree().reload_current_scene()
		elif GameManager and GameManager.matches_bound_event("map_builder", event) and menu_instance == null and _controls_menu == null:
			_toggle_custom_map_editor()
		elif GameManager and GameManager.matches_bound_event("controls_menu", event) and menu_instance == null and _map_editor == null:
			_toggle_controls_menu()


func _on_custom_map_changed() -> void:
	_rebuild_inner_walls_3d()
	_rebuild_inner_walls_2d()
	if hud and hud.has_method("refresh_mode_label"):
		hud.call("refresh_mode_label")
	# Force AI controllers to rebuild their 2D navigation graph on the next tick.
	for b in [p1_2d, p2_2d]:
		if b and is_instance_valid(b):
			var ctrl = b.get("ai_controller")
			if ctrl and is_instance_valid(ctrl):
				ctrl.set("_tactical_graph_2d", null)
				ctrl.set("_target_attack_node_id", -1)
				ctrl.set("_traversal_edges_2d", [])


func _rebuild_inner_walls_3d() -> void:
	if _inner_walls_3d == null or not is_instance_valid(_inner_walls_3d):
		return
	for c in _inner_walls_3d.get_children():
		c.queue_free()
	var walls: Array = GameManager.get_active_inner_walls_2d() if GameManager else []
	var inner_mat := _mat_metallic(Color(0.10, 0.12, 0.18), 0.35, 0.5)
	var is_custom: bool = (GameManager != null and GameManager.selected_map == GameManager.MAP_CUSTOM)
	for i in walls.size():
		var w: Dictionary = walls[i]
		var cx: float = float(w.get("x", 0.0)) / 32.0
		var cz: float = float(w.get("y", 0.0)) / 32.0
		var sx: float = maxf(float(w.get("w", 32.0)) / 32.0, 0.5)
		var sz: float = maxf(float(w.get("h", 32.0)) / 32.0, 0.5)
		var col := Color(str(w.get("color", "#33b3ff")))
		var h: float = 2.0 if is_custom else 4.0
		_add_3d_box_mat(_inner_walls_3d, Vector3(cx, h * 0.5, cz), Vector3(sx, h, sz), inner_mat)
		var edge_mat := _mat_emissive(col, 1.2)
		_add_3d_box_mat(_inner_walls_3d, Vector3(cx, h + 0.02, cz), Vector3(sx + 0.04, 0.06, sz + 0.04), edge_mat)
		if i < 4:
			_add_point_light_3d(_inner_walls_3d, Vector3(cx, h * 0.65, cz), col, 1.5, 6.5)


func _rebuild_inner_walls_2d() -> void:
	if _inner_walls_2d == null or not is_instance_valid(_inner_walls_2d):
		return
	for c in _inner_walls_2d.get_children():
		c.queue_free()
	var walls: Array = GameManager.get_active_inner_walls_2d() if GameManager else []
	var wall_col := Color(0.10, 0.12, 0.18)
	for w in walls:
		var pos := Vector2(float(w.get("x", 0.0)), float(w.get("y", 0.0)))
		var sz := Vector2(maxf(float(w.get("w", 32.0)), 16.0), maxf(float(w.get("h", 32.0)), 16.0))
		var neon := Color(str(w.get("color", "#33b3ff")))
		_add_2d_wall_neon(_inner_walls_2d, pos, sz, wall_col, neon)


func _toggle_custom_map_editor() -> void:
	if _map_editor and is_instance_valid(_map_editor):
		_map_editor.call("_on_save_and_close")
		return
	_prev_mouse_mode = Input.mouse_mode
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	if GameManager and GameManager.timer:
		_prev_timer_paused = GameManager.timer.paused
		GameManager.timer.paused = true
	var ed_script := preload("res://Scripts/CustomMapEditor.gd")
	_map_editor = ed_script.new()
	add_child(_map_editor)
	_map_editor.connect("closed", func(_saved: bool):
		_map_editor = null
		Input.mouse_mode = _prev_mouse_mode
		if GameManager and GameManager.timer:
			GameManager.timer.paused = _prev_timer_paused
	)


func _toggle_controls_menu() -> void:
	if _controls_menu and is_instance_valid(_controls_menu):
		_controls_menu.call("_close")
		return
	_prev_mouse_mode = Input.mouse_mode
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	if GameManager and GameManager.timer:
		_prev_timer_paused = GameManager.timer.paused
		GameManager.timer.paused = true
	var cm_script := preload("res://Scripts/ControlsMenu.gd")
	_controls_menu = cm_script.new()
	add_child(_controls_menu)
	_controls_menu.connect("closed", func():
		_controls_menu = null
		Input.mouse_mode = _prev_mouse_mode
		if GameManager and GameManager.timer:
			GameManager.timer.paused = _prev_timer_paused
	)


func _build_help_overlay() -> PanelContainer:
	var panel := PanelContainer.new()
	panel.name = "HelpPanel"
	panel.visible = false
	panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	panel.offset_left = 60.0
	panel.offset_top = 14.0
	panel.offset_right = -60.0
	panel.offset_bottom = -14.0
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	
	var bg_style := StyleBoxFlat.new()
	bg_style.bg_color = Color(0.05, 0.05, 0.08, 0.95)
	bg_style.border_width_left = 2
	bg_style.border_width_top = 2
	bg_style.border_width_right = 2
	bg_style.border_width_bottom = 2
	bg_style.border_color = Color(0.3, 0.5, 0.8, 0.8)
	bg_style.corner_radius_top_left = 8
	bg_style.corner_radius_top_right = 8
	bg_style.corner_radius_bottom_left = 8
	bg_style.corner_radius_bottom_right = 8
	panel.add_theme_stylebox_override("panel", bg_style)
	
	# scrollable: the AEGIS + numpad key list fits any window height
	var sc := ScrollContainer.new()
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	panel.add_child(sc)
	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 8)
	vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sc.add_child(vbox)
	
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 14)
	margin.add_theme_constant_override("margin_top", 12)
	margin.add_theme_constant_override("margin_right", 14)
	margin.add_theme_constant_override("margin_bottom", 12)
	vbox.add_child(margin)
	
	var content := VBoxContainer.new()
	content.add_theme_constant_override("separation", 3)
	margin.add_child(content)
	
	# Title
	var title := Label.new()
	title.text = "CONTROLS"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 26)
	title.add_theme_color_override("font_color", Color(0.3, 0.6, 1.0))
	content.add_child(title)
	
	var spacer1 := Control.new()
	spacer1.custom_minimum_size = Vector2(0, 4)
	content.add_child(spacer1)
	
	# P1 Section
	var p1_title := Label.new()
	p1_title.text = "PLAYER 1 — IRON MAN"
	p1_title.add_theme_font_size_override("font_size", 18)
	p1_title.add_theme_color_override("font_color", Color(0.85, 0.15, 0.15))
	content.add_child(p1_title)
	
	_add_help_line(content, "W A S D  /  Mouse", "Move  /  Steer + Aim   —   AEGIS layout")
	_add_help_line(content, "Space (tap / hold)", "Lift off  /  Climb  (fly up)")
	_add_help_line(content, "C  /  Left Ctrl", "Descend  /  Land  (fly down)")
	_add_help_line(content, "Shift", "Sprint  /  Flight Boost  (hold to boost + roll)")
	_add_help_line(content, "F", "Toggle Repulsor Flight  (cut the jets = free-fall)")
	_add_help_line(content, "V", "FRONT FLIP — somersault (on foot: launches into flight)")
	_add_help_line(content, "A / D + V", "CORKSCREW — barrel roll that shifts your flight path sideways")
	_add_help_line(content, "U", "VERTICAL LOOP — full circle, levels out (needs headroom)")
	_add_help_line(content, "Z  /  B", "REVERSAL (turn 180° and fly back)  /  AIR DASH (1.1 s lockout)")
	_add_help_line(content, "Alt (hold)", "DRIFT — air brake / slidey banked turns")
	_add_help_line(content, "LMB / RMB (hold)", "Palm Repulsor pulses / Twin Repulsor Beam (+ Aim Zoom)")
	_add_help_line(content, "1 / 2", "Core Burst (chest beam) / Shoulder Salvo (6 rockets)")
	_add_help_line(content, "3 (hold) / 4", "Fire Jets (flamethrower) / Solar Sweep (twin arm beams)")
	_add_help_line(content, "5", "AEGIS FIELD — absorbs 3 attacks in 3.2 s (9 s recharge)")
	_add_help_line(content, "Q / X", "Shock Wave (6.5 m burst) / Fracture (long-range blast)")
	_add_help_line(content, "E (flying) / Shift ram", "Dive Slam (62 m/s dive) / Boost Ram")
	_add_help_line(content, "J  (+W = Uppercut)", "Melee combo Jab-Cross-Kick   ·   2D: J / LMB = Palm Repulsor fire")
	_add_help_line(content, "K (hold) / L / S+L", "AEGIS Guard + parry / Evade dash / Back Roll")
	_add_help_line(content, "T  /  ;", "Throw C4 Sticky Bomb  /  Detonate it")
	_add_help_line(content, "[  /  ]  /  H", "Crouch  /  Prone  /  Open this manual   (Alt · Z are AEGIS keys)" )
	
	var spacer2 := Control.new()
	spacer2.custom_minimum_size = Vector2(0, 8)
	content.add_child(spacer2)
	
	# P2 Section
	var p2_title := Label.new()
	p2_title.text = "PLAYER 2 — BLUE IRON MAN (3D) / BLUE ASSASSIN (2D)"
	p2_title.add_theme_font_size_override("font_size", 18)
	p2_title.add_theme_color_override("font_color", Color(0.2, 0.4, 0.95))
	content.add_child(p2_title)
	
	_add_help_line(content, "KP 8 / 5 / 4 / 6", "Move  (KP 8 up · KP 5 down · KP 4 left · KP 6 right)")
	_add_help_line(content, ".  /  /", "Punch (Embiggen)  ·  2D: . = Grapple  /  Jump")
	_add_help_line(content, "KP Enter (hold) / KP 2", "Run  /  Crouch")
	_add_help_line(content, "KP . (numpad)", "Prone")
	_add_help_line(content, "KP /  (hold)", "AEGIS Guard — blocks 82% of frontal damage (auto-faces attacker)")
	_add_help_line(content, "KP /  (tap on impact)", "PERFECT GUARD parry — negates hit + riposte shockwave, 0.53 s invuln")
	_add_help_line(content, "KP -  (subtract)", "AEGIS FIELD — absorbs 3 attacks in 3.2 s (9 s recharge)")
	_add_help_line(content, "KP *  (multiply)", "Evade dash (invulnerability frames)")
	_add_help_line(content, "KP 5 + KP *", "Back Roll (invulnerability frames)")
	_add_help_line(content, "KP 0 (2D grapple)", "Release / bail grapple   ·   hold KP + = steer the grapple reticle")
	_add_help_line(content, "KP 7 (3D)", "ANT-MAN SHRINK toggle (0.24x) — tiny, fast, takes 42% damage")
	_add_help_line(content, "KP 9 (3D)", "ANT-MAN GIANT toggle (2.7x) — armoured (62%), slow, heavy hits")
	_add_help_line(content, "KP 0 (3D)", "Pym Stomp — shockwave 1.5 m 8 / 2.6 m 15 / 4.8 m 34 dmg")
	_add_help_line(content, "F5 hold → release (3D)", "GLOO WALL - Free Fire two-step throw: hold to show a live ice hologram (pitch down = close, pitch up = far up to 6 m; yaw follows camera), release to lob a fast ice grenade that expands into a 200 HP glacial wall. Cracks as it takes damage, melts after 22 s, blocks shots and movement for both sides, slows anyone touching the frozen Pym gel. Max 3 walls - a 4th shatters the oldest. Switch abilities while holding to cancel")
	_add_help_line(content, "F6 (3D)", "Smart Throw toggle (OFF by default) - ON: one tap on F5 deploys the Gloo Wall instantly in front of Blue, skipping the preview & grenade")
	_add_help_line(content, "KP 3 / . (3D)", "Embiggen Punch — 6 / 12 / 32 dmg by size + knockback")
	_add_help_line(content, "KP 1 (3D)", "Plant AI Clone at Crosshair - decoys evade on their own (hold KP +, press 1-9 to hop)")
	_add_help_line(content, "LMB / J / 1-4 (2D)", "AEGIS 2D kit: Palm Repulsor · Twin Beam · Core Burst · Salvo · Fire Jets · Solar Sweep")
	_add_help_line(content, "Q / X / E / T / ; (2D)", "Shock Wave · Fracture · Dive Slam · Throw C4 / Detonate")
	_add_help_line(content, "F2 (2D)", "Switch 2D Camera View")
	
	var spacer3 := Control.new()
	spacer3.custom_minimum_size = Vector2(0, 8)
	content.add_child(spacer3)
	
	# General Controls
	var gen_title := Label.new()
	gen_title.text = "GENERAL"
	gen_title.add_theme_font_size_override("font_size", 18)
	gen_title.add_theme_color_override("font_color", Color(0.7, 0.7, 0.8))
	content.add_child(gen_title)
	
	_add_help_line(content, "H  /  Shift + ?", "Toggle This Manual")
	_add_help_line(content, "M", "Mute / Unmute Game Sound")
	_add_help_line(content, "Ctrl + R", "Restart Game")
	_add_help_line(content, "Mouse", "AEGIS Shoulder Camera Look")
	_add_help_line(content, "Arrows  /  Mouse", "Steer + Aim the AEGIS camera (arrow keys = keyboard look)")
	_add_help_line(content, "F1", "Switch Camera Target (P1 ↔ P2)")
	_add_help_line(content, "F8", "Force Dimension Swap (debug)")
	
	var spacer4 := Control.new()
	spacer4.custom_minimum_size = Vector2(0, 4)
	content.add_child(spacer4)
	
	# Close hint
	var close_hint := Label.new()
	close_hint.text = "Press H (or Shift + ?) again to close"
	close_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	close_hint.add_theme_font_size_override("font_size", 16)
	close_hint.add_theme_color_override("font_color", Color(0.5, 0.5, 0.6))
	content.add_child(close_hint)
	
	return panel


func _add_help_line(parent: VBoxContainer, key: String, action: String) -> void:
	var hbox := HBoxContainer.new()
	hbox.add_theme_constant_override("separation", 20)
	parent.add_child(hbox)
	
	var key_label := Label.new()
	key_label.text = key
	key_label.custom_minimum_size = Vector2(290, 0)
	key_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	key_label.add_theme_font_size_override("font_size", 14)
	key_label.add_theme_color_override("font_color", Color(1.0, 0.95, 0.7))
	hbox.add_child(key_label)
	
	var action_label := Label.new()
	action_label.text = action
	action_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	action_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	action_label.add_theme_font_size_override("font_size", 14)
	action_label.add_theme_color_override("font_color", Color(0.85, 0.85, 0.9))
	hbox.add_child(action_label)


func _spawn_bomb_networked(spawn_pos: Vector3, vel: Vector3, ang: Vector3, pid: int) -> void:
	var bomb := RigidBody3D.new()
	bomb.contact_monitor = true
	bomb.max_contacts_reported = 4

	var cs   := CollisionShape3D.new()
	var bshp := BoxShape3D.new()
	bshp.size = Vector3(0.2, 0.12, 0.3)
	cs.shape = bshp
	bomb.add_child(cs)

	var mi   := MeshInstance3D.new()
	var bm   := BoxMesh.new()
	bm.size  = Vector3(0.2, 0.12, 0.3)
	var bmat := StandardMaterial3D.new()
	bmat.albedo_color = Color(0.2, 0.22, 0.25)
	bmat.roughness    = 0.7
	bm.material = bmat
	mi.mesh = bm
	bomb.add_child(mi)

	var strip := MeshInstance3D.new()
	var sm    := BoxMesh.new()
	sm.size   = Vector3(0.21, 0.03, 0.1)
	var smat  := StandardMaterial3D.new()
	smat.albedo_color          = Color(0.95, 0.15, 0.1)
	smat.emission_enabled      = true
	smat.emission              = Color(0.95, 0.15, 0.1)
	smat.emission_energy_multiplier = 1.5
	sm.material  = smat
	strip.position = Vector3(0, 0.05, 0)
	bomb.add_child(strip)

	var led := OmniLight3D.new()
	led.name          = "LEDLight"
	led.light_color   = Color(1.0, 0.1, 0.1)
	led.light_energy  = 3.0
	led.omni_range    = 2.5
	bomb.add_child(led)

	bomb.set_script(preload("res://Scripts/Bomb.gd"))
	bomb.set_process(true)
	bomb.set("owner_id", pid)

	add_child(bomb)
	bomb.global_position  = spawn_pos
	bomb.linear_velocity  = vel
	bomb.angular_velocity = ang


func _setup_ai() -> void:
	# Bots run only on the authority (P2P host or dedicated headless shard).
	if NetworkManager and NetworkManager.is_online and not NetworkManager.is_server_authority():
		return
	var ai_script := load("res://Scripts/AIController.gd") as GDScript
	if not ai_script:
		return
	for c in ai_controllers.values():
		if is_instance_valid(c):
			c.queue_free()
	ai_controllers.clear()
	ai_controller = null

	var bot_pids: Array = []
	if GameManager:
		for pid in GameManager.bot_pids.keys():
			var bp := int(pid)
			if bp > 0 and not bot_pids.has(bp): bot_pids.append(bp)
		if GameManager.ai_mode:
			var legacy := int(GameManager.ai_plays_as)
			if legacy > 0 and not bot_pids.has(legacy): bot_pids.append(legacy)
	bot_pids.sort()

	var roster_pids: Array = []
	for e in NetworkManager.get_roster():
		var rp := int(e.get("pid", 0))
		if rp > 0: roster_pids.append(rp)
	if roster_pids.is_empty():
		roster_pids = [1, 2]

	for pid in bot_pids:
		var ai_3d = _node_for_pid_3d(pid)
		var ai_2d = _node_for_pid_2d(pid)
		if ai_3d == null and ai_2d == null:
			continue
		var enemy_pid := 0
		var best_dist := INF
		for rpid in roster_pids:
			if rpid == pid or (rpid % 2) == (pid % 2):
				continue
			if GameManager and GameManager.get_health(rpid) <= 0.0:
				continue
			var cand = _node_for_pid_3d(rpid)
			var d: float = INF
			if cand is Node3D and ai_3d is Node3D:
				d = (cand as Node3D).global_position.distance_to((ai_3d as Node3D).global_position)
			if d < best_dist:
				best_dist = d
				enemy_pid = rpid
		if enemy_pid <= 0:
			enemy_pid = (2 if (pid % 2) == 1 else 1)
		var enemy_3d = _node_for_pid_3d(enemy_pid)
		var enemy_2d = _node_for_pid_2d(enemy_pid)
		var ctrl := Node.new()
		ctrl.name = "AIController_%d" % pid
		ctrl.set_script(ai_script)
		ctrl.set("ai_player_id", pid)
		ctrl.set("ai_difficulty", GameManager.ai_difficulty if GameManager else 2)
		add_child(ctrl)
		if ai_3d: ai_3d.set("ai_controller", ctrl)
		if ai_2d: ai_2d.set("ai_controller", ctrl)
		ctrl.call("setup", ai_3d, ai_2d, enemy_3d, enemy_2d)
		ai_controllers[pid] = ctrl
		if ai_controller == null or (GameManager and pid == int(GameManager.ai_plays_as)):
			ai_controller = ctrl


## --probe-2d: automated regression probe for the 2D bugs captured in the user's
## log godot2026-12-25T11.19.05.log:
##   A) body-to-body lock — the two 2D fighters were solid to each other, so
##      walking into the other fighter froze both in place (log: BLUE frozen
##      with Vel (0,0) while pressing keys, RED repeating identical frames 10x).
##   B) traversal-macro lockout — once the line to the target was clear the
##      executor stopped being ticked, so is_active() stayed true, the exclusive
##      lockout froze the AI brain and it only hugged the target + spam-jumped.
## Boots "vs AI (Human Blue)" in 2D (AI = Red, the grappler) and drives Blue
## with simulated key presses.
func _run_2d_probe() -> void:
	await get_tree().create_timer(0.2).timeout
	# menu background: shipped res:// art must resolve (old hardcoded d:/ path errored)
	var _mbg = menu_instance.get_node_or_null("BackgroundArt") if menu_instance else null
	_slog("[2DPROBE] menu_bg res=" + str(ResourceLoader.exists("res://menu_bg.png")) + str(" tex=") + str(_mbg != null and _mbg.texture != null) + str(" tex_size=") + str((_mbg.texture.get_size() if _mbg != null and _mbg.texture != null else Vector2.ZERO)))
	GameManager.ai_mode = true
	GameManager.ai_plays_as = 1
	GameManager.ai_difficulty = 2
	GameManager.is_3d_mode = false
	_start_game()
	await get_tree().create_timer(0.5).timeout
	if GameManager.timer:
		GameManager.timer.stop()
	var wt = GameManager.get("_warning_timer")
	if wt:
		wt.stop()
	if ai_controller == null or p1_2d == null or p2_2d == null:
		_slog("[2DPROBE] ABORT missing ai/players")
		_dump_smoke()
		get_tree().quit()
		return
	var ai = ai_controller
	_slog("[2DPROBE] start pid=" + str(ai.get("ai_player_id")) + str(" mode_3d=") + str(GameManager.is_3d_mode) + str(" p1_layer=") + str(p1_2d.collision_layer) + str(" p1_mask=") + str(p1_2d.collision_mask) + str(" p2_mask=") + str(p2_2d.collision_mask))

	# ── Phase 1: Blue walks straight into a frozen Red — must pass through ───
	ai.call("_zero_virtual_inputs")
	ai.set("_enabled", false)
	p1_2d.call("reset_state", Vector2(-260.0, 354.0))
	p2_2d.call("reset_state", Vector2(-120.0, 354.0))
	await get_tree().physics_frame
	await get_tree().physics_frame
	var p1x0: float = p1_2d.global_position.x
	var p2x0: float = p2_2d.global_position.x
	Input.action_press("p2_left")
	await get_tree().create_timer(1.5).timeout
	Input.action_release("p2_left")
	await get_tree().physics_frame
	await get_tree().physics_frame
	var p1x1: float = p1_2d.global_position.x
	var p2x1: float = p2_2d.global_position.x
	var crossed: bool = p2x1 < p1x1 - 12.0
	_slog("[2DPROBE] pass_through red_x=" + str(snappedf(p1x1, 0.1)) + str(" (was ") + str(snappedf(p1x0, 0.1)) + str(") blue_x=") + str(snappedf(p2x0, 0.1)) + str("->") + str(snappedf(p2x1, 0.1)) + str(" crossed=") + str(crossed))

	# ── Phase 2: live AI, open floor lane, clear LOS from tick 0 ─────────────
	ai.set("_enabled", true)
	p1_2d.call("reset_state", Vector2(-250.0, 354.0))
	p2_2d.call("reset_state", Vector2(150.0, 354.0))
	await get_tree().physics_frame
	var t: float = 0.0
	var lock_max: float = 0.0
	var cur_lock: float = 0.0
	var still_max: float = 0.0
	var cur_still: float = 0.0
	var hug_max: float = 0.0
	var ai_path: float = 0.0
	var wall_kicks: int = 0
	var cur_hug: float = 0.0
	var jump_hug: int = 0
	var zips: int = 0
	var min_dist: float = 99999.0
	var max_dist: float = 0.0
	var states: Dictionary = {}
	var prev_grapple: int = int(p1_2d.get("_grapple_state"))
	var prev_p1: Vector2 = p1_2d.global_position
	var blue_start_x: float = p2_2d.global_position.x
	var blue_max_step: float = 0.0
	var blue_pressed_t: float = 0.0
	var blue_blocked_t: float = 0.0
	var press_at: float = 3.0
	var release_at: float = 5.0
	var prev_p2: Vector2 = p2_2d.global_position
	while t < 14.0:
		await get_tree().create_timer(0.1).timeout
		t += 0.1
		var p1p: Vector2 = p1_2d.global_position
		var p2p: Vector2 = p2_2d.global_position
		var d: float = p1p.distance_to(p2p)
		min_dist = minf(min_dist, d)
		max_dist = maxf(max_dist, d)
		var st: int = int(ai.get("_state"))
		states[st] = int(states.get(st, 0)) + 1
		var ex = ai.get("_traversal_executor_2d")
		if ex != null and ex.call("is_active") and bool(ai.call("_is_path_clear_2d", p1p, p2p)):
			cur_lock += 0.1
		else:
			cur_lock = 0.0
		lock_max = maxf(lock_max, cur_lock)
		var mv: Vector2 = ai.get("_virt_move")
		var p1_moved: float = p1p.distance_to(prev_p1)
		if mv.length() > 0.2 and p1_moved < 0.5:
			cur_still += 0.1
		else:
			cur_still = 0.0
		still_max = maxf(still_max, cur_still)
		if d < 44.0:
			cur_hug += 0.1
			if bool(ai.get("_virt_jump")):
				jump_hug += 1
		else:
			cur_hug = 0.0
		hug_max = maxf(hug_max, cur_hug)
		var gs: int = int(p1_2d.get("_grapple_state"))
		if gs == 2 and prev_grapple != 2:
			zips += 1
		prev_grapple = gs
		ai_path += p1_moved
		if bool(ai.get("_virt_walljump")):
			wall_kicks += 1
		prev_p1 = p1p
		# human: walk left into Red for 2 s, mid-run
		var pressing: bool = Input.is_action_pressed("p2_left")
		if t >= press_at and t < release_at:
			if not pressing:
				Input.action_press("p2_left")
			blue_pressed_t += 0.1
			if p2p.distance_to(prev_p2) < 0.5:
				blue_blocked_t += 0.1
		elif pressing:
			Input.action_release("p2_left")
		blue_max_step = maxf(blue_max_step, p2p.distance_to(prev_p2))
		prev_p2 = p2p
		if float(GameManager.get_health(2)) < 50.0 or float(GameManager.get_health(1)) < 50.0:
			_smoke_heal()
	if Input.is_action_pressed("p2_left"):
		Input.action_release("p2_left")
	_slog("[2DPROBE] ai_run dur=14.0 lockout_max_s=" + str(snappedf(lock_max, 0.1)) + str(" still_max_s=") + str(snappedf(still_max, 0.1)) + str(" hug_max_s=") + str(snappedf(hug_max, 0.1)) + str(" jump_while_hug=") + str(jump_hug) + str(" zips=") + str(zips) + str(" dist=") + str(snappedf(min_dist, 0.1)) + str("..") + str(snappedf(max_dist, 0.1)) + str(" ai_path=") + str(snappedf(ai_path, 1.0)) + str(" wall_kicks=") + str(wall_kicks) + str(" states=") + str(states))
	_slog("[2DPROBE] human blue_start_x=" + str(snappedf(blue_start_x, 0.1)) + str(" blue_end_x=") + str(snappedf(p2_2d.global_position.x, 0.1)) + str(" max_step=") + str(snappedf(blue_max_step, 0.01)) + str(" pressed_s=") + str(snappedf(blue_pressed_t, 0.1)) + str(" blocked_s=") + str(snappedf(blue_blocked_t, 0.1)))
	_slog("[2DPROBE] RESULT pass_through=" + str(crossed) + str(" lockout_free=") + str(lock_max < 0.45) + str(" ai_not_frozen=") + str(still_max < 1.5 and ai_path > 250.0) + str(" human_free=") + str(blue_blocked_t <= 0.3))
	_slog("[2DPROBE] DONE")
	_dump_smoke()
	get_tree().quit()


## --bench: CPU / frame-time profiling hook. Boots a 2D vs-AI match, samples the
## engine monitors for 5 s, flips to 3D, samples again, and logs fps, process /
## physics ms per frame, draw calls, node/object counts and the cost of one AI
## tick (2D and 3D).
func _run_bench() -> void:
	await get_tree().create_timer(0.2).timeout
	GameManager.ai_mode = true
	GameManager.ai_plays_as = 1
	GameManager.ai_difficulty = 2
	GameManager.is_3d_mode = false
	_start_game()
	await get_tree().create_timer(0.5).timeout
	if GameManager.timer:
		GameManager.timer.stop()
	var wt = GameManager.get("_warning_timer")
	if wt:
		wt.stop()
	_slog("[BENCH] vsync=" + str(DisplayServer.window_get_vsync_mode()) + " max_fps=" + str(Engine.max_fps) + " tps=" + str(Engine.physics_ticks_per_second) + " method=" + str(RenderingServer.get_current_rendering_method()) + " vp=" + str(get_viewport().get_visible_rect().size) + " win=" + str(DisplayServer.window_get_size()) + " refresh=" + str(DisplayServer.screen_get_refresh_rate()))
	for pass_i in 2:
		var tag: String = "2d" if pass_i == 0 else "3d"
		if pass_i == 1:
			GameManager.is_3d_mode = true
			GameManager.mode_changed.emit(true)
			await get_tree().create_timer(0.6).timeout
		await get_tree().create_timer(1.0).timeout
		GameManager.prof.clear()
		GameManager.prof_on = true
		var t0: int = Time.get_ticks_usec()
		var frames0: int = Engine.get_frames_drawn()
		var proc_sum: float = 0.0
		var phys_sum: float = 0.0
		var n: int = 0
		while Time.get_ticks_usec() - t0 < 5000000:
			await get_tree().process_frame
			proc_sum += Performance.get_monitor(Performance.TIME_PROCESS)
			phys_sum += Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS)
			n += 1
		GameManager.prof_on = false
		var secs: float = float(Time.get_ticks_usec() - t0) / 1000000.0
		var frames: int = Engine.get_frames_drawn() - frames0
		_slog("[BENCH] " + tag + " fps=" + str(snappedf(float(frames) / maxf(secs, 0.001), 0.1)) + str(" n=") + str(n) + str(" process_ms=") + str(snappedf(proc_sum / maxf(1.0, float(n)) * 1000.0, 0.01)) + str(" physics_ms=") + str(snappedf(phys_sum / maxf(1.0, float(n)) * 1000.0, 0.01)) + str(" draw_calls=") + str(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)) + str(" nodes=") + str(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)) + str(" objects=") + str(Performance.get_monitor(Performance.OBJECT_COUNT)) + str(" mem_mb=") + str(snappedf(Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0, 1.0)))
		_slog("[BENCH] " + tag + " prof_ms_total n=" + str(n) + " " + GameManager.prof_line())
		var ai0: int = Time.get_ticks_usec()
		if ai_controller != null:
			ai_controller.call("_process", 0.016)
		for ctrl in ai_controllers.values():
			if is_instance_valid(ctrl) and ctrl != ai_controller:
				ctrl.call("_process", 0.016)
		_slog("[BENCH] " + tag + " ai_tick_ms=" + str(snappedf(float(Time.get_ticks_usec() - ai0) / 1000.0, 0.01)))
	_slog("[BENCH] DONE")
	_dump_smoke()
	get_tree().quit()


## Instances the Blender-made COL vehicle (Assets/Veh_GreenCrane.glb) under the 3D
## environment with a solid box collider. Returns the spawned root, or null when
## the asset is missing (the game then simply runs without the prop).
func _spawn_col_vehicle(parent: Node3D, spawn_pos: Vector3 = VEH_SPAWN_POS) -> Node3D:
	if parent == null or not ResourceLoader.exists(VEH_SCENE_PATH):
		return null
	var truck_script := preload("res://Scripts/DrivableTruck.gd")
	var veh := CharacterBody3D.new()
	veh.set_script(truck_script)
	parent.add_child(veh)
	var ok: bool = bool(veh.call("setup", VEH_SCENE_PATH, spawn_pos, VEH_SPAWN_YAW_DEG))
	if not ok:
		veh.queue_free()
		return null
	return veh


func _veh_collect(n: Node, xf: Transform3D, info: Dictionary) -> void:
	var t := xf
	if n is Node3D:
		t = xf * (n as Node3D).transform
	if n is MeshInstance3D:
		var mesh: Mesh = (n as MeshInstance3D).mesh
		if mesh != null:
			var ab: AABB = t * mesh.get_aabb()
			info["meshes"] = int(info["meshes"]) + 1
			if int(info["meshes"]) == 1:
				info["aabb"] = ab
			else:
				info["aabb"] = (info["aabb"] as AABB).merge(ab)
			for s in mesh.get_surface_count():
				info["surfaces"] = int(info["surfaces"]) + 1
				var arr: Array = mesh.surface_get_arrays(s)
				var verts = arr[Mesh.ARRAY_VERTEX]
				var vc: int = (verts as PackedVector3Array).size() if verts != null else 0
				var idx = arr[Mesh.ARRAY_INDEX]
				var tc: int = int((idx as PackedInt32Array).size()) / 3 if idx != null else vc / 3
				info["tris"] = int(info["tris"]) + tc
	for c in n.get_children():
		_veh_collect(c, t, info)


## --veh-probe: verifies the imported COL vehicle asset in-engine (node tree,
## mesh/triangle stats, world AABB), spawns it in the arena and saves two proof
## screenshots (veh_probe_1/2.png + .jpg, 800 px) plus draw-call numbers.
func _run_veh_probe() -> void:
	await get_tree().create_timer(0.2).timeout
	GameManager.ai_mode = true
	GameManager.ai_plays_as = 1
	GameManager.is_3d_mode = true
	_start_game()
	await get_tree().create_timer(0.5).timeout
	if GameManager.timer:
		GameManager.timer.stop()
	var wt = GameManager.get("_warning_timer")
	if wt:
		wt.stop()
	var v: Node3D = null
	for n in get_tree().get_nodes_in_group("col_vehicle"):
		v = n as Node3D
		break
	if v == null:
		_slog("[VEH] spawn=FAILED asset_exists=" + str(ResourceLoader.exists(VEH_SCENE_PATH)))
		_dump_smoke()
		get_tree().quit()
		return
	_slog("[VEH] spawn=ok root=" + str(v.name) + " pos=" + str(v.global_position.snapped(Vector3(0.001, 0.001, 0.001))) + " yaw=" + str(v.rotation_degrees.y))
	for c in v.find_children("*", "Node3D", true, false):
		var c3 := c as Node3D
		var w: Vector3 = c3.global_position - v.global_position
		_slog("[VEH] node=" + str(v.get_path_to(c)) + " local=" + str(c3.position.snapped(Vector3(0.001, 0.001, 0.001))) + " world_rel=" + str(w.snapped(Vector3(0.01, 0.01, 0.01))))
	var info := {"meshes": 0, "surfaces": 0, "tris": 0, "aabb": AABB()}
	_veh_collect(v, Transform3D(), info)
	var ab: AABB = info["aabb"]
	_slog("[VEH] meshes=" + str(info["meshes"]) + " surfaces=" + str(info["surfaces"]) + " tris=" + str(info["tris"]) + " aabb_pos=" + str(ab.position.snapped(Vector3(0.01, 0.01, 0.01))) + " aabb_size=" + str(ab.size.snapped(Vector3(0.01, 0.01, 0.01))))
	_slog("[VEH] draw_calls_with_prop=" + str(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)))
	# free camera proof shots
	var cam := Camera3D.new()
	cam.name = "VehProbeCam"
	cam.fov = 52.0
	cam.far = 200.0
	env_3d.add_child(cam)
	cam.make_current()
	var p: Vector3 = v.global_position
	# cameras stay INSIDE the arena (inner wall faces at x/z = +-12)
	cam.look_at_from_position(Vector3(3.4, 2.9, 5.2), p + Vector3(0.0, 1.15, 0.0), Vector3.UP)
	await get_tree().create_timer(0.4).timeout
	await _smoke_shot("veh_probe_1")
	cam.look_at_from_position(Vector3(6.6, 1.95, 4.2), p + Vector3(0.0, 1.15, 0.0), Vector3.UP)
	await get_tree().create_timer(0.4).timeout
	await _smoke_shot("veh_probe_2")
	# player-vs-prop collision sanity: walk P1 into the vehicle box and confirm it stops
	var p1: CharacterBody3D = p1_3d
	if p1 != null:
		var target: Vector3 = p + Vector3(0.0, 0.0, 0.0)
		p1.global_position = p + Vector3(0.0, 0.0, -4.4)
		for i in 90:
			p1.velocity = (target - p1.global_position).normalized() * 5.0
			p1.move_and_slide()
			await get_tree().physics_frame
		_slog("[VEH] collide p1_z_rel=" + str(snappedf(p1.global_position.z - p.z, 0.01)) + " blocked=" + str(p1.global_position.z - p.z < -1.0))
	_slog("[VEH] DONE")
	_dump_smoke()
	get_tree().quit()


func _run_glue_throw_probe() -> void:
	await get_tree().create_timer(0.2).timeout
	_start_game()
	await get_tree().create_timer(0.6).timeout
	if GameManager.timer:
		GameManager.timer.stop()
	var wt = GameManager.get("_warning_timer")
	if wt:
		wt.stop()
	var p1 = p1_3d
	var p2 = p2_3d
	var cam = env_3d.get_node_or_null("Camera3D")
	if p1 == null or p2 == null or cam == null:
		_slog("[GTHROW] FAIL no bodies")
		get_tree().quit()
		return
	var ctrl = p2.get("ai_controller")
	if ctrl:
		ctrl.set_process(false)
		ctrl.set_physics_process(false)
	for g in get_tree().get_nodes_in_group("glue_walls_3d"):
		if is_instance_valid(g):
			g.call("shatter")
	p1.global_position = Vector3(0.0, 0.05, -11.0)
	p2.global_position = Vector3(0.0, 0.05, -5.5)
	p1.velocity = Vector3.ZERO
	p2.velocity = Vector3.ZERO
	if cam.get("target") != p2:
		cam.call("cycle_target")
	await get_tree().create_timer(0.3).timeout
	cam.set("_yaw", 0.0)
	cam.set("_pitch", -0.80)
	var key_ev := func(code: int, down: bool):
		var ev := InputEventKey.new()
		ev.physical_keycode = code
		ev.pressed = down
		Input.parse_input_event(ev)
	# 1) hold F5: live hologram preview, pitch down -> close
	key_ev.call(KEY_F5, true)
	await get_tree().create_timer(0.20).timeout
	var prev: Node3D = p2.get("_glue_preview")
	var pnear: Vector3 = prev.global_position
	var near_dist: float = p2.global_position.distance_to(pnear)
	var vis_near: bool = prev.visible
	if DisplayServer.get_name() != "headless":
		await _smoke_shot("_gluepreview_1_close")
	# 2) pitch up -> preview moves further, yaw follows camera
	cam.set("_pitch", 0.25)
	await get_tree().create_timer(0.15).timeout
	var pfar: Vector3 = prev.global_position
	var far_dist: float = p2.global_position.distance_to(pfar)
	var yaw_err: float = absf(wrapf(prev.rotation.y - (float(cam.call("get_yaw")) + PI), -PI, PI))
	if DisplayServer.get_name() != "headless":
		await _smoke_shot("_gluepreview_2_far")
	_slog("[GTHROW] preview vis=%s near=%.2f far=%.2f yaw_err=%.3f y=%.2f" % [str(vis_near), near_dist, far_dist, yaw_err, pfar.y])
	# 3) release F5 -> fast grenade arc -> wall at the locked spot
	key_ev.call(KEY_F5, false)
	await get_tree().create_timer(0.06).timeout
	var in_flight: bool = bool(p2.get("_glue_throwing"))
	var hidden_after_release: bool = not prev.visible
	if DisplayServer.get_name() != "headless":
		await _smoke_shot("_gluegrenade")
	await get_tree().create_timer(0.35).timeout
	var ws: Array = get_tree().get_nodes_in_group("glue_walls_3d")
	var wall_err: float = 999.0
	var dyaw: float = 999.0
	if ws.size() > 0:
		wall_err = (ws[0] as Node3D).global_position.distance_to(pfar)
		dyaw = absf((ws[0] as Node3D).rotation.y - prev.rotation.y)
	_slog("[GTHROW] landed in_flight=%s preview_hidden=%s err=%.3f dyaw=%.3f walls=%d" % [str(in_flight), str(hidden_after_release), wall_err, dyaw, ws.size()])
	# 4) cancel: hold F5 then use another Blue ability -> no wall on release
	p2.set("_glue_cd", 0.0)
	key_ev.call(KEY_F5, true)
	await get_tree().create_timer(0.12).timeout
	key_ev.call(KEY_KP_1, true)
	await get_tree().create_timer(0.12).timeout
	var cancel_hidden: bool = not prev.visible
	key_ev.call(KEY_KP_1, false)
	key_ev.call(KEY_F5, false)
	await get_tree().create_timer(0.30).timeout
	var after_cancel: int = get_tree().get_nodes_in_group("glue_walls_3d").size()
	_slog("[GTHROW] cancel preview_hidden=%s walls=%d (expect %d)" % [str(cancel_hidden), after_cancel, ws.size()])
	# 5) F6 Smart Throw: one tap on F5 deploys instantly, no preview
	key_ev.call(KEY_F6, true)
	await get_tree().create_timer(0.10).timeout
	key_ev.call(KEY_F6, false)
	var smart: bool = bool(p2.get("glue_smart_throw"))
	p2.set("_glue_cd", 0.0)
	key_ev.call(KEY_F5, true)
	await get_tree().create_timer(0.12).timeout
	var smart_walls: int = get_tree().get_nodes_in_group("glue_walls_3d").size()
	var smart_preview: bool = prev.visible
	key_ev.call(KEY_F5, false)
	await get_tree().create_timer(0.12).timeout
	_slog("[GTHROW] smart=%s walls %d->%d preview_visible=%s" % [str(smart), after_cancel, smart_walls, str(smart_preview)])
	_slog("[GTHROW] DONE")
	get_tree().quit()

func vi3_keys_ok(ctrl: Node) -> bool:
	var vi: Dictionary = ctrl.call("get_virtual_input_3d")
	return vi.has("glue_wall") and vi.has("implant_clone") and vi.has("body_hop")


## --nplayer-probe: verify PID-keyed roster/health, authority damage + scoring,
## round-state snapshots and NetBus input routing with 4 players.
func _run_nplayer_probe() -> void:
	await get_tree().create_timer(0.2).timeout
	NetworkManager.is_online = true
	NetworkManager.is_host = true
	NetworkManager.set_local_pid(1)
	NetworkManager._roster.clear()
	NetworkManager._peer_to_pid.clear()
	for pid in [1, 2, 3, 4]:
		NetworkManager._register_pid(pid, pid, false)
	NetworkManager.is_game_started = true
	_start_game()
	await get_tree().create_timer(0.4).timeout
	if GameManager.timer: GameManager.timer.stop()
	var wt = GameManager.get("_warning_timer")
	if wt: wt.stop()
	_slog("[NPLAYER] roster=" + str(NetworkManager.get_roster().size()) + " spawned3d=" + str(_spawned_3d.size()) + " spawned2d=" + str(_spawned_2d.size()))
	_slog("[NPLAYER] hp3=" + str(GameManager.get_health(3)) + " hp4=" + str(GameManager.get_health(4)) + " armed3=" + str(GameManager.is_armed(3)) + " armed4=" + str(GameManager.is_armed(4)) + " local1=" + str(_node_for_pid_3d(1).get("is_local")) + " local3=" + str(_node_for_pid_3d(3).get("is_local")))
	GameManager.apply_damage(3, 25.0, 1, "pulse", Vector3.ZERO)
	_slog("[NPLAYER] dmg hp3=" + str(GameManager.get_health(3)) + " (expect 75)")
	GameManager.apply_damage(3, 100.0, 1, "beam", Vector3.ZERO)
	_slog("[NPLAYER] kill hp3=" + str(GameManager.get_health(3)) + " score1=" + str(GameManager.get_score(1)) + " state=" + GameManager.round_state + " alive=" + str(GameManager.get_alive_pids()))
	var snap := GameManager.get_round_snapshot()
	snap["health"][4] = 40.0
	GameManager.apply_round_snapshot(snap)
	_slog("[NPLAYER] snap hp4=" + str(GameManager.get_health(4)) + " (expect 40) alive=" + str(GameManager.get_alive_pids()))
	var b3 = _node_for_pid_3d(3)
	var env = NetworkManager.make_envelope("input", {}, 3)
	b3.call("_on_netbus_input", "input", {"pid": 3, "inp": {"move": Vector2(1, 0), "lmb": true}}, 3, env)
	_slog("[NPLAYER] net_inp_move=" + str(b3.get("_net_inp").get("move", Vector2.ZERO)) + " net_inp_lmb=" + str(b3.get("_net_inp").get("lmb", false)))
	var snap2 := GameManager.get_round_snapshot()
	snap2["state"] = "playing"
	snap2["over"] = false
	snap2["health"][3] = 100.0
	snap2["health"][4] = 100.0
	GameManager.apply_round_snapshot(snap2)
	var p1b = _node_for_pid_3d(1)
	var p3b = _node_for_pid_3d(3)
	var p4b = _node_for_pid_3d(4)
	p1b.global_position = Vector3(0.0, 0.05, -11.0)
	p3b.global_position = Vector3(2.5, 0.05, -5.0)
	p4b.global_position = Vector3(0.0, 0.05, -5.0)
	var w1 = p1b.get("_weapon")
	var hit4 = w1.call("_try_damage", {"collider": p4b, "position": p4b.global_position + Vector3.UP, "normal": Vector3.UP}, 25.0, "pulse")
	_slog("[NPLAYER] weapon_hit_pid4 landed=" + str(hit4) + " hp4=" + str(GameManager.get_health(4)) + " (expect 75)")
	GameManager.combat_hit(1, 3, 20.0, "beam", Vector3.ZERO)
	_slog("[NPLAYER] combat_hit pid3 hp=" + str(GameManager.get_health(3)) + " (expect 80)")
	var wall = _authority_spawn_gloo(4, p4b.global_position + Vector3(0.0, 0.0, -2.5), 0.0, true, false)
	if wall != null:
		var wid = int(wall.get("wall_id"))
		_authority_damage_wall(wid, 60.0)
		_slog("[NPLAYER] gloo_pid4 id=" + str(wid) + " owner=" + str(wall.get("owner_pid")) + " hp=" + str(wall.get("hp")) + " cracks=" + str(wall.get("crack_stage")) + " (expect 140/1)")
		_authority_damage_wall(wid, 200.0)
		await get_tree().create_timer(0.25).timeout
		_slog("[NPLAYER] gloo_broken=" + str(not is_instance_valid(wall)))
	else:
		_slog("[NPLAYER] gloo_pid4 FAIL null")
	var bomb := Bomb.new()
	env_3d.add_child(bomb)
	bomb.set("owner_id", 1)
	bomb.global_position = Vector3(1.0, 0.05, -5.0)
	bomb.call("_do_explode", true)
	_slog("[NPLAYER] bomb hp3=" + str(GameManager.get_health(3)) + " hp4=" + str(GameManager.get_health(4)) + " (both < 80)")

	# Step 4: restart_match() on >2 PIDs (exercises WeaponFactory.clear_all null guards).
	GameManager.restart_match()
	await get_tree().create_timer(0.2).timeout
	_slog("[NPLAYER] restart_match roster=" + str(NetworkManager.get_roster().size()) + " hp3=" + str(GameManager.get_health(3)) + " hp4=" + str(GameManager.get_health(4)) + " (expect 100 / 100)")

	# Step 4: authority-only AI bot driving a PID > 2 through the virtual-input path.
	GameManager.set_bot(3, true)
	_setup_ai()
	var ai3 = ai_controllers.get(3)
	var ai3_pid := -1
	var attached := false
	var enemy_pid := -1
	var move_len := 0.0
	var channels := false
	var acked := false
	if ai3 != null:
		ai3_pid = int(ai3.get("ai_player_id"))
		attached = (_node_for_pid_3d(3).get("ai_controller") == ai3)
		var e3 = ai3.get("_enemy_3d")
		if e3 != null: enemy_pid = int(e3.get("player_id"))
		for i in 20:
			ai3.call("_process_prof", 0.016)
			var step_vi: Dictionary = ai3.call("get_virtual_input_3d")
			var step_mv: Vector2 = step_vi.get("move", Vector2.ZERO)
			move_len = maxf(move_len, step_mv.length())
		channels = vi3_keys_ok(ai3)
		ai3.set("_virt_glue_wall", {"pos": Vector3.ZERO, "yaw": 0.0})
		ai3.call("ack_oneshot_3d")
		acked = (ai3.get("_virt_glue_wall") == null)
		_slog("[NPLAYER] ai_bot pid=" + str(ai3_pid) + " attached=" + str(attached) + " enemy=" + str(enemy_pid) + " move=" + str(snappedf(move_len, 0.01)) + " channels=" + str(channels) + " ack=" + str(acked))
	else:
		_slog("[NPLAYER] ai_bot FAIL null")
	# Simulate a joining client: wipe local controllers, then call _setup_ai as non-authority.
	for c in ai_controllers.values():
		if is_instance_valid(c): c.queue_free()
	ai_controllers.clear()
	ai_controller = null
	var prev_host: bool = NetworkManager.is_host
	NetworkManager.is_host = false
	_setup_ai()
	var client_controllers := ai_controllers.size()
	NetworkManager.is_host = prev_host
	_setup_ai()
	_slog("[NPLAYER] ai_authority client_controllers=" + str(client_controllers) + " authority_controllers=" + str(ai_controllers.size()) + " (expect 0 / 1)")

	# Step 4: HUD scoreboard for 4 players.
	if hud and hud.has_method("get_scoreboard_lines"):
		hud.call("_refresh_scoreboard")
		var lines: Array = hud.call("get_scoreboard_lines")
		var hdr_node = hud.get("_scoreboard_vbox").get_node_or_null("Header") if hud.get("_scoreboard_vbox") != null else null
		var hdr_text := (hdr_node as Label).text if hdr_node is Label else ""
		_slog("[NPLAYER] hud_scoreboard rows=" + str(lines.size()) + " header=" + hdr_text + " visible=" + str(hud.get("_scoreboard_panel").visible))
	_slog("[NPLAYER] DONE")
	get_tree().quit()


## --netsec-probe: binary delta snapshot round-trip + authority validation checks.
func _run_netsec_probe() -> void:
	await get_tree().create_timer(0.2).timeout
	NetworkManager.is_online = true
	NetworkManager.is_host = true
	NetworkManager.set_local_pid(1)
	NetworkManager._roster.clear()
	NetworkManager._peer_to_pid.clear()
	for pid in [1, 2, 3, 4]:
		NetworkManager._register_pid(pid, pid, false)
	NetworkManager.is_game_started = true
	_start_game()
	await get_tree().create_timer(0.4).timeout
	if GameManager.timer: GameManager.timer.stop()
	var wt = GameManager.get("_warning_timer")
	if wt: wt.stop()

	# ── 1) Binary snapshot: full packet size + delta + round-trip ──
	GameManager.set_round_state(GameManager.ROUND_PLAYING, false)
	GameManager.is_3d_mode = true
	var p3 := _node_for_pid_3d(3)
	var p4 := _node_for_pid_3d(4)
	p3.global_position = Vector3(2.0, 0.9, -3.0)
	p4.global_position = Vector3(-2.0, 0.9, -3.0)
	GameManager._health[3] = 75.0
	GameManager._health[4] = 40.0
	GameManager._scores[1] = 2
	var full := _build_binary_snapshot(2, true)
	var full_bytes := full.size()
	var max_bytes := 8 + 4 * 23
	_slog("[NETSEC] snap_full bytes=%d max=%d ok=%s" % [full_bytes, max_bytes, str(full_bytes <= max_bytes and full_bytes >= 12)])
	apply_binary_snapshot(full)
	_slog("[NETSEC] snap_decode hp3=" + str(GameManager.get_health(3)) + " hp4=" + str(GameManager.get_health(4)) + " score1=" + str(GameManager.get_score(1)) + " state=" + GameManager.round_state)
	var delta := _build_binary_snapshot(2, false)
	_slog("[NETSEC] snap_delta unchanged_bytes=%d (expect 8)" % [delta.size()])
	GameManager._health[4] = 35.0
	var delta2 := _build_binary_snapshot(2, false)
	apply_binary_snapshot(delta2)
	_slog("[NETSEC] snap_delta1 changed_bytes=%d hp4=%d (expect 35)" % [delta2.size(), int(GameManager.get_health(4))])
	_slog("[NETSEC] snap_stats=" + str(_snap_stats))

	# ── 2) Damage validation: forged sender / amount / self / rate limit ──
	GameManager._health[2] = 100.0
	var env1 := NetworkManager.make_envelope("damage", {}, 1)
	GameManager._on_netbus_damage("damage", {"source": 3, "target": 2, "amount": 10.0, "from": Vector3.ZERO}, 1, env1)
	var forged_sender_hp := GameManager.get_health(2)
	GameManager._on_netbus_damage("damage", {"source": 1, "target": 2, "amount": 999.0, "from": Vector3.ZERO}, 1, env1)
	var forged_amount_hp := GameManager.get_health(2)
	GameManager._on_netbus_damage("damage", {"source": 1, "target": 1, "amount": 5.0, "from": Vector3.ZERO}, 1, env1)
	var self_hp := GameManager.get_health(1)
	var env3 := NetworkManager.make_envelope("damage", {}, 3)
	GameManager._on_netbus_damage("damage", {"source": 3, "target": 4, "amount": 10.0, "from": Vector3.ZERO}, 3, env3)
	var wrong_team_hp := GameManager.get_health(4)
	GameManager._on_netbus_damage("damage", {"source": 1, "target": 2, "amount": 1.0, "from": Vector3.ZERO}, 1, env1)
	_slog("[NETSEC] dmg forged_sender_hp=%d forged_amount_hp=%d self_hp=%d wrong_team_hp=%d valid_hp=%.0f" % [
		int(forged_sender_hp), int(forged_amount_hp), int(self_hp), int(wrong_team_hp), GameManager.get_health(2)])
	# 25 small hits in <500 ms -> rate limit caps at 20 per window.
	GameManager._health[2] = 100.0
	GameManager._dmg_rate.clear()
	for i in 25:
		GameManager._on_netbus_damage("damage", {"source": 1, "target": 2, "amount": 1.0, "from": Vector3.ZERO}, 1, env1)
	_slog("[NETSEC] dmg_rate hp2=%.0f (expect 80 from 20 capped hits)" % [GameManager.get_health(2)])

	# ── 3) Input + transform validation ──
	var env3b := NetworkManager.make_envelope("input", {}, 3)
	p3.call("_on_netbus_input", "input", {"pid": 3, "inp": {"move": Vector2(999, 0), "lmb": true, "evil": 1}}, 1, env3b)
	var blocked_inp: Dictionary = p3.get("_net_inp")
	p3.call("_on_netbus_input", "input", {"pid": 3, "inp": {"move": Vector2(999, 0), "lmb": true, "evil": 1}}, 3, env3b)
	var clean_inp: Dictionary = p3.get("_net_inp")
	_slog("[NETSEC] input forged_sender_move=%s clean_move=%s clean_lmb=%s clean_keys=%d" % [
		str(blocked_inp.get("move", Vector2.ZERO)), str(clean_inp.get("move", Vector2.ZERO)),
		str(clean_inp.get("lmb", false)), clean_inp.size()])
	p3.apply_net_state(Vector3(999.0, 99.0, 999.0), Vector3(999.0, 0.0, 0.0), 0.0)
	_slog("[NETSEC] transform_clamped pos=(%.1f, %.1f, %.1f) vel_len=%.1f" % [
		p3.get("_snap_pos").x, p3.get("_snap_pos").y, p3.get("_snap_pos").z, p3.get("_snap_vel").length()])
	_slog("[NETSEC] DONE")
	get_tree().quit()
