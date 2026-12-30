extends Node
## GameManager.gd (Autoload) — the single brain of Di-Wall.
## Owns the random dimension-swap timer AND the shared, cross-dimension health
## so damage dealt in either State persists through swaps. Everything else
## listens; nothing else decides.
##
## Step 2 (N-player): health/scores/round state are PID-keyed (1..32); damage is
## resolved on the authority peer only and replicated as round-state snapshots.

# --- Dimension state ---
# is_3d_mode == true  -> State A (3D Ground-Walk. Red team is powerful.)
# is_3d_mode == false -> State B (2D Wall-Walk.   Blue team is powerful.)
signal mode_changed(is_3d_mode)
signal swap_incoming(next_is_3d_mode)   # fired warning_lead_time before a swap

# --- Combat / shared health ---
signal health_changed(player_id, current, maximum)
signal player_died(player_id)
signal game_over(winner_id)
signal damage_dealt(target_id: int, amount: float)
signal weapon_changed(pid: int, weapon_name: String)
signal bomb_spawned(spawn_pos: Vector3, vel: Vector3, ang: Vector3, pid: int)
signal bomb_exploded(bomb_node: Node)
signal round_state_changed(state: String)
signal scores_changed(scores: Dictionary)
signal countdown_changed(seconds_left: int)
signal custom_map_changed
signal controls_changed

const MAX_PLAYERS := 32
const ROUND_LOBBY     := "lobby"
const ROUND_COUNTDOWN := "countdown"
const ROUND_PLAYING   := "playing"
const ROUND_ENDED     := "ended"


func spawn_bomb_networked(spawn_pos: Vector3, vel: Vector3, ang: Vector3, pid: int) -> void:
	bomb_spawned.emit(spawn_pos, vel, ang, pid)
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online:
		rpc("_rpc_sync_spawn_bomb", spawn_pos, vel, ang, pid)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_sync_spawn_bomb(spawn_pos: Vector3, vel: Vector3, ang: Vector3, pid: int) -> void:
	if not is_inside_tree(): return
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online and multiplayer.get_remote_sender_id() != 1:
		return
	if pid < 1 or pid > MAX_PLAYERS: return
	if absf(spawn_pos.x) > 20.0 or absf(spawn_pos.z) > 20.0 or spawn_pos.y < -2.0 or spawn_pos.y > 25.0:
		return
	if vel.length() > 60.0: return
	bomb_spawned.emit(spawn_pos, vel, ang, pid)

@export var min_swap_time: float = 15.0
@export var max_swap_time: float = 45.0
@export var warning_lead_time: float = 3.0
@export var max_health: float = 100.0

var is_3d_mode: bool = true
var round_state: String = ROUND_LOBBY
var countdown_seconds: float = 0.0
var _last_countdown_int: int = -1

# Stubs consumed by MainMenu.gd; online PvP ignores ai_mode entirely.
var ai_mode:       bool = false
var ai_plays_as:   int  = 0
var ai_difficulty: int  = 1
var bot_pids: Dictionary = {}   # PID -> true for N-player bots driven on the authority

func set_bot(pid: int, enabled: bool) -> void:
	if pid <= 0 or pid > MAX_PLAYERS: return
	if enabled: bot_pids[pid] = true
	else: bot_pids.erase(pid)

func is_bot(pid: int) -> bool:
	return bot_pids.has(pid) or (ai_mode and ai_plays_as == pid)

# Chosen on the launch screen. Main.gd uses this index to build the same
# layout in both dimensions; NetworkManager forwards it to online guests.
var selected_map: int = 0
const MAP_CUSTOM := 3
const MAP_NAMES := ["CROSSFIRE", "CITADEL", "SWITCHBACK", "CUSTOM"]
const CUSTOM_MAP_PATH := "user://custom_map.json"

# Default Z-shaped inner maze walls (2D shadow coords: center x/y, size w/h, hex color).
const DEFAULT_INNER_WALLS_2D := [
	{"x": -128.0, "y": -128.0, "w": 256.0, "h": 32.0, "color": "#33b3ff"}, # A
	{"x": 0.0,    "y": 0.0,    "w": 32.0,  "h": 288.0, "color": "#33b3ff"}, # B
	{"x": 128.0,  "y": 128.0,  "w": 256.0, "h": 32.0, "color": "#33b3ff"}, # C
]

# User-authored interactive planes for the CUSTOM arena (center x/y in [-384, 384]).
var custom_planes: Array = []

# ===========================================================================
# Customizable Control Settings (persisted to user://controls.json)
# ===========================================================================
const CONTROLS_PATH := "user://controls.json"

# Each entry: "type": "key" | "mouse", "code": int (Key or MouseButton).
# Actions present in InputMap are also updated live inside InputMap.
const CONTROL_DEFS := [
	# --- P1 Red: Movement & Flight ---
	{"id": "p1_up",       "cat": "P1", "label": "Move Forward / Up",      "type": "key",   "code": KEY_W,            "action": "p1_up"},
	{"id": "p1_down",     "cat": "P1", "label": "Move Back / Down",       "type": "key",   "code": KEY_S,            "action": "p1_down"},
	{"id": "p1_left",     "cat": "P1", "label": "Move Left",              "type": "key",   "code": KEY_A,            "action": "p1_left"},
	{"id": "p1_right",    "cat": "P1", "label": "Move Right",             "type": "key",   "code": KEY_D,            "action": "p1_right"},
	{"id": "p1_jump",     "cat": "P1", "label": "Jump / Flight Lift",     "type": "key",   "code": KEY_SPACE,        "action": "p1_jump"},
	{"id": "p1_run",      "cat": "P1", "label": "Run / Flight Boost",     "type": "key",   "code": KEY_SHIFT,        "action": ""},
	{"id": "p1_crouch",   "cat": "P1", "label": "Crouch",                 "type": "key",   "code": KEY_BRACKETLEFT,  "action": ""},
	{"id": "p1_prone",    "cat": "P1", "label": "Prone",                  "type": "key",   "code": KEY_BRACKETRIGHT, "action": ""},
	{"id": "p1_fly",      "cat": "P1", "label": "Toggle Flight (3D)",     "type": "key",   "code": KEY_F,            "action": ""},
	{"id": "p1_descend",  "cat": "P1", "label": "Descend / Land (3D)",    "type": "key",   "code": KEY_C,            "action": ""},
	# --- P1 Red: Combat & Grapple ---
	{"id": "p1_primary",  "cat": "P1", "label": "Palm Repulsor (LMB)",    "type": "mouse", "code": MOUSE_BUTTON_LEFT,  "action": ""},
	{"id": "p1_beam",     "cat": "P1", "label": "Twin Beam / Aim (RMB)",  "type": "mouse", "code": MOUSE_BUTTON_RIGHT, "action": ""},
	{"id": "p1_melee",    "cat": "P1", "label": "Melee / 2D Grapple",     "type": "key",   "code": KEY_J,            "action": "p1_grapple"},
	{"id": "p1_core",     "cat": "P1", "label": "Core Burst",             "type": "key",   "code": KEY_1,            "action": ""},
	{"id": "p1_salvo",    "cat": "P1", "label": "Shoulder Salvo",         "type": "key",   "code": KEY_2,            "action": ""},
	{"id": "p1_jets",     "cat": "P1", "label": "Fire Jets",              "type": "key",   "code": KEY_3,            "action": ""},
	{"id": "p1_sweep",    "cat": "P1", "label": "Solar Sweep",            "type": "key",   "code": KEY_4,            "action": ""},
	{"id": "p1_shock",    "cat": "P1", "label": "Shock Wave",             "type": "key",   "code": KEY_Q,            "action": ""},
	{"id": "p1_fracture", "cat": "P1", "label": "Fracture Blast",         "type": "key",   "code": KEY_X,            "action": ""},
	{"id": "p1_slam",     "cat": "P1", "label": "Dive Slam (Flying)",     "type": "key",   "code": KEY_E,            "action": ""},
	{"id": "p1_bomb",     "cat": "P1", "label": "Throw C4 Bomb",          "type": "key",   "code": KEY_T,            "action": ""},
	{"id": "p1_detonate", "cat": "P1", "label": "Detonate C4 Bomb",       "type": "key",   "code": KEY_SEMICOLON,    "action": ""},
	# --- P1 Red: Air Maneuvers ---
	{"id": "p1_flip",     "cat": "P1", "label": "Air Flip / Corkscrew",   "type": "key",   "code": KEY_V,            "action": ""},
	{"id": "p1_loop",     "cat": "P1", "label": "Vertical Loop",          "type": "key",   "code": KEY_U,            "action": ""},
	{"id": "p1_reverse",  "cat": "P1", "label": "180° Reversal",          "type": "key",   "code": KEY_Z,            "action": ""},
	{"id": "p1_dash",     "cat": "P1", "label": "Air Dash",               "type": "key",   "code": KEY_B,            "action": ""},
	{"id": "p1_drift",    "cat": "P1", "label": "Air Drift (Hold)",       "type": "key",   "code": KEY_ALT,          "action": ""},
	{"id": "p1_vehicle",  "cat": "P1", "label": "Enter / Exit Truck",     "type": "key",   "code": KEY_G,            "action": ""},
	# --- P2 Blue: Movement & Combat ---
	{"id": "p2_up",       "cat": "P2", "label": "Move Forward / Up",      "type": "key",   "code": KEY_KP_8,         "action": "p2_up"},
	{"id": "p2_down",     "cat": "P2", "label": "Move Back / Down",       "type": "key",   "code": KEY_KP_5,         "action": "p2_down"},
	{"id": "p2_left",     "cat": "P2", "label": "Move Left",              "type": "key",   "code": KEY_KP_4,         "action": "p2_left"},
	{"id": "p2_right",    "cat": "P2", "label": "Move Right",             "type": "key",   "code": KEY_KP_6,         "action": "p2_right"},
	{"id": "p2_jump",     "cat": "P2", "label": "Jump",                   "type": "key",   "code": KEY_SLASH,        "action": "p2_jump"},
	{"id": "p2_fire",     "cat": "P2", "label": "Fire / Punch",           "type": "key",   "code": KEY_PERIOD,       "action": "p2_fire"},
	{"id": "p2_run",      "cat": "P2", "label": "Run",                    "type": "key",   "code": KEY_KP_ENTER,     "action": ""},
	{"id": "p2_crouch",   "cat": "P2", "label": "Crouch",                 "type": "key",   "code": KEY_KP_2,         "action": ""},
	{"id": "p2_prone",    "cat": "P2", "label": "Prone",                  "type": "key",   "code": KEY_KP_PERIOD,    "action": ""},
	{"id": "p2_shrink",   "cat": "P2", "label": "Ant-Man Shrink",         "type": "key",   "code": KEY_KP_7,         "action": ""},
	{"id": "p2_giant",    "cat": "P2", "label": "Ant-Man Giant",          "type": "key",   "code": KEY_KP_9,         "action": ""},
	{"id": "p2_stomp",    "cat": "P2", "label": "Pym Stomp / Bail",       "type": "key",   "code": KEY_KP_0,         "action": ""},
	{"id": "p2_guard",    "cat": "P2", "label": "AEGIS Guard (Hold)",     "type": "key",   "code": KEY_KP_DIVIDE,    "action": ""},
	{"id": "p2_dodge",    "cat": "P2", "label": "Evade / Back Roll",      "type": "key",   "code": KEY_KP_MULTIPLY,  "action": ""},
	{"id": "p2_field",    "cat": "P2", "label": "Aegis Field",            "type": "key",   "code": KEY_KP_SUBTRACT,  "action": ""},
	{"id": "p2_clone",    "cat": "P2", "label": "Plant Clone",            "type": "key",   "code": KEY_KP_1,         "action": ""},
	{"id": "p2_hop_mod",  "cat": "P2", "label": "Body-Hop / Steer Mod",   "type": "key",   "code": KEY_KP_ADD,       "action": ""},
	{"id": "p2_glue",     "cat": "P2", "label": "Glue Wall (Hold->Aim)",  "type": "key",   "code": KEY_F5,           "action": ""},
	{"id": "p2_smart",    "cat": "P2", "label": "Glue Smart Throw",       "type": "key",   "code": KEY_F6,           "action": ""},
	{"id": "p2_vehicle",  "cat": "P2", "label": "Enter / Exit Truck",     "type": "key",   "code": KEY_ENTER,        "action": ""},
	# --- Camera & View ---
	{"id": "cam_left",      "cat": "CAM", "label": "3D Look Left",          "type": "key",   "code": KEY_LEFT,         "action": ""},
	{"id": "cam_right",     "cat": "CAM", "label": "3D Look Right",         "type": "key",   "code": KEY_RIGHT,        "action": ""},
	{"id": "cam_up",        "cat": "CAM", "label": "3D Look Up",            "type": "key",   "code": KEY_UP,           "action": ""},
	{"id": "cam_down",      "cat": "CAM", "label": "3D Look Down",          "type": "key",   "code": KEY_DOWN,         "action": ""},
	{"id": "cam_target",    "cat": "CAM", "label": "Cycle 3D Target (P1/P2)","type": "key",  "code": KEY_F1,           "action": ""},
	{"id": "toggle_camera", "cat": "CAM", "label": "Toggle 2D Camera View", "type": "key",   "code": KEY_F2,           "action": "toggle_camera"},
	# --- System ---
	{"id": "map_builder",   "cat": "SYS", "label": "Custom Map Builder",  "type": "key",   "code": KEY_F7,           "action": ""},
	{"id": "force_swap",    "cat": "SYS", "label": "Force Dimension Swap","type": "key",   "code": KEY_F8,           "action": "force_swap"},
	{"id": "controls_menu", "cat": "SYS", "label": "Open Controls Menu",  "type": "key",   "code": KEY_F9,           "action": ""},
]

var control_bindings: Dictionary = {}   # id -> {"type": "key"|"mouse", "code": int}
var mouse_sensitivity: float = 0.00206
var invert_y: bool = false
var cam_base_fov: float = 61.0
var cam_base_dist: float = 4.4
var cam_shoulder_offset: float = 0.79
var cam_rig_lift: float = 0.48
var cam_p2_chase: bool = false
var cam_shake_enabled: bool = true
var cam_2d_preset: int = 0   # 0 = Overview, 1 = Follow / Eye View
var _def_by_id: Dictionary = {}


func get_map_name() -> String:
	return MAP_NAMES[clampi(selected_map, 0, MAP_NAMES.size() - 1)]


func get_starter_custom_planes() -> Array:
	return [
		{"x": -224.0, "y": 144.0,  "w": 176.0, "h": 24.0, "color": "#33b3ff"},
		{"x": 0.0,    "y": 32.0,   "w": 224.0, "h": 24.0, "color": "#45d178"},
		{"x": 224.0,  "y": -96.0,  "w": 176.0, "h": 24.0, "color": "#ffcf38"},
		{"x": -192.0, "y": -176.0, "w": 160.0, "h": 24.0, "color": "#f24dd4"},
		{"x": 192.0,  "y": 208.0,  "w": 160.0, "h": 24.0, "color": "#ff7a2e"},
	]


func get_active_inner_walls_2d() -> Array:
	if selected_map == MAP_CUSTOM:
		return custom_planes
	return DEFAULT_INNER_WALLS_2D


func save_custom_planes() -> void:
	var f := FileAccess.open(CUSTOM_MAP_PATH, FileAccess.WRITE)
	if f == null:
		push_warning("GameManager: failed to save custom map to %s" % CUSTOM_MAP_PATH)
		return
	f.store_string(JSON.stringify(custom_planes, "\t"))
	f.close()


func load_custom_planes() -> void:
	if not FileAccess.file_exists(CUSTOM_MAP_PATH):
		custom_planes = get_starter_custom_planes()
		return
	var f := FileAccess.open(CUSTOM_MAP_PATH, FileAccess.READ)
	if f == null:
		custom_planes = get_starter_custom_planes()
		return
	var parsed = JSON.parse_string(f.get_as_text())
	f.close()
	if parsed is Array:
		var clean: Array = []
		for item in parsed:
			if item is Dictionary:
				var w := clampf(float(item.get("w", 128.0)), 32.0, 768.0)
				var h := clampf(float(item.get("h", 24.0)), 16.0, 768.0)
				var x := clampf(float(item.get("x", 0.0)), -384.0 + w * 0.5, 384.0 - w * 0.5)
				var y := clampf(float(item.get("y", 0.0)), -384.0 + h * 0.5, 384.0 - h * 0.5)
				clean.append({
					"x": x,
					"y": y,
					"w": w,
					"h": h,
					"color": str(item.get("color", "#33b3ff")),
				})
		custom_planes = clean
	else:
		custom_planes = get_starter_custom_planes()


func set_custom_planes(planes: Array, save_to_disk: bool = true) -> void:
	custom_planes = planes.duplicate(true)
	if save_to_disk:
		save_custom_planes()
	custom_map_changed.emit()


func _init_control_defs() -> void:
	_def_by_id.clear()
	control_bindings.clear()
	for d in CONTROL_DEFS:
		var cid: String = str(d["id"])
		_def_by_id[cid] = d
		control_bindings[cid] = {"type": str(d["type"]), "code": int(d["code"])}


func get_binding(cid: String) -> Dictionary:
	if control_bindings.has(cid):
		return control_bindings[cid]
	if _def_by_id.has(cid):
		var d: Dictionary = _def_by_id[cid]
		return {"type": str(d["type"]), "code": int(d["code"])}
	return {"type": "key", "code": 0}


func get_bound_key(cid: String, fallback: int = 0) -> int:
	var b := get_binding(cid)
	if str(b.get("type", "key")) == "key":
		return int(b.get("code", fallback))
	return fallback


func is_bound_pressed(cid: String) -> bool:
	var b := get_binding(cid)
	var btype: String = str(b.get("type", "key"))
	var code: int = int(b.get("code", 0))
	if code == 0:
		return false
	if btype == "mouse":
		return Input.is_mouse_button_pressed(code as MouseButton)
	return Input.is_physical_key_pressed(code as Key)


func matches_bound_event(cid: String, event: InputEvent) -> bool:
	var b := get_binding(cid)
	var btype: String = str(b.get("type", "key"))
	var code: int = int(b.get("code", 0))
	if btype == "key" and event is InputEventKey:
		var ek := event as InputEventKey
		var kc: int = int(ek.physical_keycode) if int(ek.physical_keycode) != 0 else int(ek.keycode)
		return kc == code or int(ek.keycode) == code
	if btype == "mouse" and event is InputEventMouseButton:
		return int((event as InputEventMouseButton).button_index) == code
	return false


func set_binding(cid: String, btype: String, code: int, save_to_disk: bool = true) -> void:
	control_bindings[cid] = {"type": btype, "code": code}
	_apply_input_map_for(cid)
	if save_to_disk:
		save_controls()
	controls_changed.emit()


func reset_controls(category: String = "") -> void:
	for d in CONTROL_DEFS:
		if category != "" and str(d["cat"]) != category:
			continue
		var cid: String = str(d["id"])
		control_bindings[cid] = {"type": str(d["type"]), "code": int(d["code"])}
		_apply_input_map_for(cid)
	if category == "" or category == "CAM":
		mouse_sensitivity = 0.00206
		invert_y = false
		cam_base_fov = 61.0
		cam_base_dist = 4.4
		cam_shoulder_offset = 0.79
		cam_rig_lift = 0.48
		cam_p2_chase = false
		cam_shake_enabled = true
		cam_2d_preset = 0
	save_controls()
	controls_changed.emit()


func _apply_input_map_for(cid: String) -> void:
	if not _def_by_id.has(cid):
		return
	var action: String = str(_def_by_id[cid].get("action", ""))
	if action == "":
		return
	var b := get_binding(cid)
	var targets: Array[String] = [action]
	# Keep p1_fire synchronized with p1_grapple (same slot in default project.godot).
	if action == "p1_grapple":
		targets.append("p1_fire")
	for act in targets:
		if not InputMap.has_action(act):
			continue
		InputMap.action_erase_events(act)
		if str(b.get("type", "key")) == "mouse":
			var mb := InputEventMouseButton.new()
			mb.button_index = int(b.get("code", 1)) as MouseButton
			InputMap.action_add_event(act, mb)
		else:
			var ev := InputEventKey.new()
			ev.physical_keycode = int(b.get("code", 0)) as Key
			InputMap.action_add_event(act, ev)


func apply_all_input_maps() -> void:
	for cid in control_bindings.keys():
		_apply_input_map_for(str(cid))


func binding_to_text(cid: String) -> String:
	var b := get_binding(cid)
	var code: int = int(b.get("code", 0))
	if str(b.get("type", "key")) == "mouse":
		match code:
			MOUSE_BUTTON_LEFT: return "LMB"
			MOUSE_BUTTON_RIGHT: return "RMB"
			MOUSE_BUTTON_MIDDLE: return "MMB"
			MOUSE_BUTTON_XBUTTON1: return "Mouse 4"
			MOUSE_BUTTON_XBUTTON2: return "Mouse 5"
			_: return "Mouse %d" % code
	if code == 0:
		return "Unbound"
	var txt := OS.get_keycode_string(code as Key)
	if txt == "":
		return "Key %d" % code
	return txt


func save_controls() -> void:
	var f := FileAccess.open(CONTROLS_PATH, FileAccess.WRITE)
	if f == null:
		return
	var data := {
		"mouse_sensitivity": mouse_sensitivity,
		"invert_y": invert_y,
		"cam_base_fov": cam_base_fov,
		"cam_base_dist": cam_base_dist,
		"cam_shoulder_offset": cam_shoulder_offset,
		"cam_rig_lift": cam_rig_lift,
		"cam_p2_chase": cam_p2_chase,
		"cam_shake_enabled": cam_shake_enabled,
		"cam_2d_preset": cam_2d_preset,
		"bindings": control_bindings,
	}
	f.store_string(JSON.stringify(data, "\t"))
	f.close()


func load_controls() -> void:
	if FileAccess.file_exists(CONTROLS_PATH):
		var f := FileAccess.open(CONTROLS_PATH, FileAccess.READ)
		if f != null:
			var parsed = JSON.parse_string(f.get_as_text())
			f.close()
			if parsed is Dictionary:
				mouse_sensitivity = clampf(float(parsed.get("mouse_sensitivity", 0.00206)), 0.0005, 0.01)
				invert_y = bool(parsed.get("invert_y", false))
				cam_base_fov = clampf(float(parsed.get("cam_base_fov", 61.0)), 45.0, 95.0)
				cam_base_dist = clampf(float(parsed.get("cam_base_dist", 4.4)), 2.0, 9.0)
				cam_shoulder_offset = clampf(float(parsed.get("cam_shoulder_offset", 0.79)), -1.5, 1.5)
				cam_rig_lift = clampf(float(parsed.get("cam_rig_lift", 0.48)), 0.0, 1.6)
				cam_p2_chase = bool(parsed.get("cam_p2_chase", false))
				cam_shake_enabled = bool(parsed.get("cam_shake_enabled", true))
				cam_2d_preset = clampi(int(parsed.get("cam_2d_preset", 0)), 0, 1)
				var saved_b = parsed.get("bindings", {})
				if saved_b is Dictionary:
					for k in saved_b.keys():
						var cid := str(k)
						if _def_by_id.has(cid) and saved_b[k] is Dictionary:
							control_bindings[cid] = {
								"type": str(saved_b[k].get("type", "key")),
								"code": int(saved_b[k].get("code", 0)),
							}
	apply_all_input_maps()

var timer: Timer
var _warning_timer: Timer
var _warned_this_cycle: bool = false

var _health: Dictionary = {1: 100.0, 2: 100.0}   # pid -> hp (1..MAX_PLAYERS)
var _scores: Dictionary = {}                      # pid -> kills
var _is_over: bool = false
var _last_winner: int = -1

# Step 2: authority-side anti-cheat validation.
const MAX_NET_DAMAGE := 60.0
const DMG_WINDOW_MSEC := 500
const DMG_MAX_PER_WINDOW := 20
const MAX_NET_WALL_DAMAGE := 200.0
var _dmg_rate: Dictionary = {}    # pid -> [window_start_msec, count]

func _check_dmg_rate(pid: int) -> bool:
	var now := Time.get_ticks_msec()
	var rec: Array = _dmg_rate.get(pid, [0, 0])
	if now - int(rec[0]) >= DMG_WINDOW_MSEC:
		rec = [now, 1]
	else:
		rec[1] = int(rec[1]) + 1
	_dmg_rate[pid] = rec
	return int(rec[1]) <= DMG_MAX_PER_WINDOW

## True only on the authority, with an envelope pid matching the sender's roster pid.
func _validate_net_actor(sender_peer: int, env: Dictionary, claimed_pid: int) -> bool:
	if claimed_pid <= 0 or claimed_pid > MAX_PLAYERS:
		return false
	var nm = get_node_or_null("/root/NetworkManager")
	if nm == null or not nm.is_server_authority():
		return false
	if int(env.get("pid", -1)) != claimed_pid:
		return false
	if nm.is_online and nm.get_pid_for_peer(sender_peer) != claimed_pid:
		return false
	return true

func _body_pos_for_pid(pid: int) -> Vector3:
	var main := get_tree().root.get_node_or_null("Main")
	if main and main.has_method("_node_for_pid_3d"):
		var b = main.call("_node_for_pid_3d", pid)
		if b and is_instance_valid(b):
			return b.global_position
	return Vector3.ZERO


func _ready() -> void:
	randomize()
	process_mode = Node.PROCESS_MODE_ALWAYS  # never freeze the swap brain

	ensure_roster()
	load_custom_planes()
	_init_control_defs()
	load_controls()

	var nm = get_node_or_null("/root/NetworkManager")
	if nm:
		if not nm.is_registered_netbus_handler("damage"):
			nm.register_handler("damage", _on_netbus_damage)
		if not nm.is_registered_netbus_handler("round_state"):
			nm.register_handler("round_state", _on_netbus_round_state)
		if not nm.is_registered_netbus_handler("rematch"):
			nm.register_handler("rematch", _on_netbus_rematch)
		if not nm.is_registered_netbus_handler("weapon_fire"):
			nm.register_handler("weapon_fire", _on_netbus_weapon_fire)

	timer = Timer.new()
	timer.one_shot = true
	timer.timeout.connect(_on_timer_timeout)
	add_child(timer)

	_warning_timer = Timer.new()
	_warning_timer.one_shot = true
	_warning_timer.timeout.connect(_on_warning_timeout)
	add_child(_warning_timer)

	_start_random_timer()


## Make sure every pid in the roster (and the offline 1/2 pair) has health/score.
func ensure_roster() -> void:
	var pids: Dictionary = {1: true, 2: true}
	var nm = get_node_or_null("/root/NetworkManager")
	if nm:
		for entry in nm.get_roster():
			var ep := int(entry.get("pid", 0))
			if ep > 0:
				pids[ep] = true
	var changed := false
	for p in pids.keys():
		var pid := clampi(int(p), 1, MAX_PLAYERS)
		if not _health.has(pid):
			_health[pid] = max_health
			_scores[pid] = 0
			changed = true
		elif not _scores.has(pid):
			_scores[pid] = 0
	if changed and not _is_over:
		round_state_changed.emit(round_state)


func get_health_map() -> Dictionary:
	return _health.duplicate()


func get_score_map() -> Dictionary:
	return _scores.duplicate()


func get_alive_pids() -> Array:
	var out: Array = []
	for pid in _health.keys():
		if float(_health[pid]) > 0.0:
			out.append(int(pid))
	out.sort()
	return out


func get_winner_id() -> int:
	var alive := get_alive_pids()
	if alive.size() == 1:
		return alive[0]
	if alive.is_empty():
		return -1
	var best: int = alive[0]
	for pid in alive:
		if int(_scores.get(pid, 0)) > int(_scores.get(best, 0)):
			best = pid
	return best


func _process(delta: float) -> void:
	if round_state == ROUND_COUNTDOWN:
		var nm = get_node_or_null("/root/NetworkManager")
		if nm and nm.is_online and not nm.is_server_authority():
			return
		countdown_seconds = maxf(countdown_seconds - delta, 0.0)
		var sec_int := int(ceil(countdown_seconds))
		if sec_int != _last_countdown_int:
			_last_countdown_int = sec_int
			countdown_changed.emit(sec_int)
			_broadcast_round_state()
		if countdown_seconds <= 0.0:
			_last_countdown_int = 0
			set_round_state(ROUND_PLAYING)


func start_pre_game_countdown(duration: float = 3.0) -> void:
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online and not nm.is_server_authority():
		return
	countdown_seconds = maxf(duration, 0.5)
	_last_countdown_int = int(ceil(countdown_seconds))
	round_state = ROUND_COUNTDOWN
	round_state_changed.emit(ROUND_COUNTDOWN)
	countdown_changed.emit(_last_countdown_int)
	_broadcast_round_state()


func set_round_state(state: String, broadcast: bool = true) -> void:
	if round_state == state:
		return
	round_state = state
	round_state_changed.emit(state)
	if broadcast:
		_broadcast_round_state()


func get_round_snapshot() -> Dictionary:
	return {
		"t": "round_state",
		"state": round_state,
		"countdown": int(ceil(countdown_seconds)) if round_state == ROUND_COUNTDOWN else 0,
		"is_3d": is_3d_mode,
		"health": _health.duplicate(),
		"scores": _scores.duplicate(),
		"alive": get_alive_pids(),
		"winner": get_winner_id(),
		"over": _is_over,
	}


func _broadcast_round_state() -> void:
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online and nm.is_server_authority():
		nm.send_to_clients("round_state", get_round_snapshot())


func _on_netbus_round_state(_t: String, payload: Dictionary, _sender_peer: int, _env: Dictionary) -> void:
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_server_authority():
		return
	apply_round_snapshot(payload)


func apply_round_snapshot(snap: Dictionary) -> void:
	if snap.is_empty():
		return
	var new_state: String = str(snap.get("state", round_state))
	var hp_map: Dictionary = snap.get("health", {}) if snap.get("health", {}) is Dictionary else {}
	var sc_map: Dictionary = snap.get("scores", {}) if snap.get("scores", {}) is Dictionary else {}
	var new_mode: bool = bool(snap.get("is_3d", is_3d_mode))
	var new_over: bool = bool(snap.get("over", _is_over))
	for pid in hp_map.keys():
		var p := clampi(int(pid), 1, MAX_PLAYERS)
		var hp := clampf(float(hp_map[pid]), 0.0, max_health)
		var prev := float(_health.get(p, hp))
		_health[p] = hp
		if sc_map.has(p):
			_scores[p] = clampi(int(sc_map[p]), 0, 9999)
		if prev != hp:
			health_changed.emit(p, hp, max_health)
		if prev > 0.0 and hp <= 0.0:
			player_died.emit(p)
	if bool(snap.get("scores_changed", false)) or not sc_map.is_empty():
		scores_changed.emit(_scores.duplicate())
	if new_mode != is_3d_mode:
		is_3d_mode = new_mode
		mode_changed.emit(is_3d_mode)
	if round_state != new_state:
		round_state = new_state
		round_state_changed.emit(new_state)
	if snap.has("countdown") and new_state == ROUND_COUNTDOWN:
		var cd := int(snap.get("countdown", 0))
		if cd != _last_countdown_int:
			_last_countdown_int = cd
			countdown_seconds = float(cd)
			countdown_changed.emit(cd)
	_is_over = new_over
	var winner := int(snap.get("winner", -1))
	if _is_over and winner > 0 and winner != _last_winner:
		_last_winner = winner
		game_over.emit(int(snap["winner"]))


func restart() -> void:
	_is_over = false
	ensure_roster()
	for pid in _health.keys():
		_health[pid] = max_health
		_scores[pid] = 0
	is_3d_mode = true
	timer.stop()
	_warning_timer.stop()
	set_round_state(ROUND_COUNTDOWN)
	get_tree().reload_current_scene()
	_start_random_timer()


var auto_swap_enabled: bool = false


func _start_random_timer() -> void:
	if not auto_swap_enabled:
		timer.stop()
		_warning_timer.stop()
		return
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online and not nm.is_server_authority():
		timer.stop()
		_warning_timer.stop()
		return

	_warned_this_cycle = false
	var next_interval: float = randf_range(min_swap_time, max_swap_time)
	timer.start(next_interval)

	var warn_at: float = next_interval - warning_lead_time
	if warn_at > 0.0:
		_warning_timer.start(warn_at)


func _on_warning_timeout() -> void:
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online and not nm.is_server_authority():
		return
	if _warned_this_cycle:
		return
	_warned_this_cycle = true
	swap_incoming.emit(not is_3d_mode)
	if nm and nm.is_online:
		rpc("_rpc_sync_warning", not is_3d_mode)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_sync_warning(next_is_3d: bool) -> void:
	if not is_inside_tree(): return
	_warned_this_cycle = true
	swap_incoming.emit(next_is_3d)


func _on_timer_timeout() -> void:
	swap_dimension()


## Flip the active dimension. Public so a debug key can force it.
## Online: only the server authority triggers the swap; the result is RPC'd.
func swap_dimension() -> void:
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online and not nm.is_server_authority():
		return
	is_3d_mode = not is_3d_mode
	mode_changed.emit(is_3d_mode)
	_play_state_change_cues(is_3d_mode)
	_warned_this_cycle = false
	if nm and nm.is_online:
		rpc("_rpc_sync_swap", is_3d_mode)
		_broadcast_round_state()
	_start_random_timer()


@rpc("any_peer", "call_remote", "reliable")
func _rpc_sync_swap(mode: bool) -> void:
	if not is_inside_tree(): return
	is_3d_mode = mode
	mode_changed.emit(is_3d_mode)
	_play_state_change_cues(is_3d_mode)
	_warned_this_cycle = false


func _play_state_change_cues(_is_3d_mode: bool) -> void:
	# The HUD turns these into a real screen flash.
	pass


# ---------------------------------------------------------------------------
# Combat API — the single source of truth for both dimensions.
# ---------------------------------------------------------------------------

## True when this player is the powerful/armed one in the CURRENT mode.
## Odd pids = Red/Iron Man team (3D), even pids = Blue/Ant-Man team (2D).
## 1 and 2 keep the exact original 2-player behaviour.
func is_armed(player_id: int) -> bool:
	if player_id <= 0:
		return false
	if player_id % 2 == 1:
		return is_3d_mode          # Red/Iron Man is armed in State A (3D).
	return not is_3d_mode          # Blue/Ant-Man is armed in State B (2D).


func get_health(player_id: int) -> float:
	return float(_health.get(player_id, 0.0))


func get_score(player_id: int) -> int:
	return int(_scores.get(player_id, 0))


## Authority-only damage entry point. Clients forward their intent to the
## authority over NetBus and never mutate local health.
## `source_pid` identifies the attacker for kill scoring; `weapon` is the tag
## ("pulse", "beam", "melee", "bomb", ...). Legacy callers that passed
## `(target, amount, from_pos, kind)` are still accepted.
func apply_damage(target_pid: int, amount: float, source_pid: Variant = -1, weapon: String = "", from_pos: Vector3 = Vector3.ZERO) -> void:
	var src_pid: int = -1
	var origin: Vector3 = from_pos
	var wpn: String = weapon
	if source_pid is Vector3:
		origin = source_pid
	elif source_pid is int:
		src_pid = int(source_pid)
	target_pid = clampi(target_pid, 1, MAX_PLAYERS)
	ensure_roster()

	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online and not nm.is_server_authority():
		nm.send_to_authority("damage", {
			"target": target_pid, "amount": amount,
			"source": src_pid, "weapon": wpn, "from": origin,
		})
		return
	_apply_damage_authoritative(target_pid, amount, src_pid, wpn, origin)


func _on_netbus_damage(_t: String, payload: Dictionary, sender_peer: int, env: Dictionary) -> void:
	var src := int(payload.get("source", -1))
	if not _validate_net_actor(sender_peer, env, src):
		return
	var target_pid := int(payload.get("target", 0))
	var amount := float(payload.get("amount", 0.0))
	if target_pid < 1 or target_pid > MAX_PLAYERS or target_pid == src or not _health.has(target_pid):
		return
	if (target_pid % 2) == (src % 2):
		return
	if amount <= 0.0 or amount > MAX_NET_DAMAGE or not _check_dmg_rate(src):
		return
	var from_pos = payload.get("from", Vector3.ZERO)
	if not (from_pos is Vector3):
		from_pos = Vector3.ZERO
	if (from_pos as Vector3).distance_to(_body_pos_for_pid(src)) > 60.0:
		return
	_apply_damage_authoritative(target_pid, amount, src, str(payload.get("weapon", "")), from_pos)


func _apply_damage_authoritative(target_pid: int, amount: float, source_pid: int, weapon: String, from_pos: Vector3) -> void:
	if _is_over or round_state == ROUND_ENDED or round_state == ROUND_COUNTDOWN or round_state == ROUND_LOBBY or not _health.has(target_pid):
		return
	if is_3d_mode and weapon != "zone":
		var grp := "p%d_body_3d" % target_pid
		for n in get_tree().get_nodes_in_group(grp):
			if n is Node3D and not bool(n.get("is_idle_clone")) and bool(n.get_meta("in_own_safe_zone", false)):
				return
	# 3D duels: the defending side carries the AEGIS shield kit. Every hit
	# is offered to it first (Aegis Field absorb / guard / parry / evade i-frames).
	if is_3d_mode and not is_armed(target_pid):
		var sh := _live_kit_for_pid(target_pid, "aegis_shield_3d")
		if sh != null and sh.has_method("receive_hit"):
			amount = float(sh.call("receive_hit", amount, from_pos, weapon))
			if amount <= 0.0:
				return
		# Ant-Man size scaling: tiny is evasive (42% damage), giant is
		# armoured (62% damage). Normal size is unchanged (1.0).
		var an := _live_kit_for_pid(target_pid, "antman_powers_3d")
		if an != null and an.has_method("incoming_mult"):
			amount *= float(an.call("incoming_mult", weapon))
	_health[target_pid] = clampf(float(_health[target_pid]) - amount, 0.0, max_health)
	health_changed.emit(target_pid, _health[target_pid], max_health)
	damage_dealt.emit(target_pid, amount)
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online:
		rpc("_rpc_sync_health", target_pid, _health[target_pid])
		_broadcast_round_state()
	if float(_health[target_pid]) <= 0.0:
		if source_pid > 0 and source_pid != target_pid and _scores.has(source_pid):
			_scores[source_pid] = int(_scores[source_pid]) + 1
			scores_changed.emit(_scores.duplicate())
		_end_game(target_pid)


## Returns the shield / Ant-Man node owned by a specific live player body —
## after a body-hop the abandoned shell still sits in the group but must not
## soak hits. Kept `_live_p2_kit` as a compatibility wrapper.
func _live_kit_for_pid(pid: int, group_name: String) -> Node:
	for n in get_tree().get_nodes_in_group(group_name):
		if not is_instance_valid(n):
			continue
		var p = n.get("_player")
		if p == null or not is_instance_valid(p):
			continue
		if int(p.get("player_id")) != pid:
			continue
		if p.get("is_idle_clone") == true or p.get("_is_dead") == true:
			continue
		return n
	return null


func _live_p2_kit(group_name: String) -> Node:
	return _live_kit_for_pid(2, group_name)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_sync_health(pid: int, hp: float) -> void:
	if not is_inside_tree() or _is_over: return
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online and multiplayer.get_remote_sender_id() != 1:
		return
	if pid < 1 or pid > MAX_PLAYERS: return
	var clamped := clampf(float(hp), 0.0, max_health)
	_health[pid] = clamped
	health_changed.emit(pid, clamped, max_health)
	if clamped <= 0.0:
		_end_game(pid)


signal match_restarted

func _end_game(dead_id: int) -> void:
	if _is_over:
		return
	_is_over = true
	_last_winner = -1
	set_round_state(ROUND_ENDED)
	timer.stop()
	_warning_timer.stop()
	var winner_id: int = get_winner_id()
	if winner_id <= 0:
		winner_id = 2 if dead_id == 1 else 1
	player_died.emit(dead_id)
	game_over.emit(winner_id)
	_broadcast_round_state()


func request_rematch() -> void:
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online:
		nm.send_to_authority("rematch", {})
	restart_match()


func _on_netbus_rematch(_t: String, _payload: Dictionary, _sender_peer: int, _env: Dictionary) -> void:
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_server_authority():
		rpc("_rpc_sync_rematch")


## Weapon / bomb damage entry point: clients send a single "weapon_fire" intent
## (optionally including a Gloo Wall hit) to the authority; only the authority
## calls apply_damage() and GlueWall.damage_wall() and replicates the results.
func combat_hit(source_pid: int, target_pid: int, amount: float, weapon: String = "",
		origin: Vector3 = Vector3.ZERO, wall_id: int = 0, wall_dmg: float = 0.0) -> void:
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online and not nm.is_server_authority():
		nm.send_to_authority("weapon_fire", {
			"source": source_pid, "target": target_pid, "amount": amount,
			"weapon": weapon, "origin": origin,
			"wall_id": wall_id, "wall_dmg": wall_dmg,
		})
		return
	if target_pid > 0 and amount > 0.0:
		apply_damage(target_pid, amount, source_pid, weapon, origin)
	if wall_id > 0 and wall_dmg > 0.0:
		var main := get_tree().root.get_node_or_null("Main")
		if main and main.has_method("_authority_damage_wall"):
			main.call("_authority_damage_wall", wall_id, wall_dmg)


func _on_netbus_weapon_fire(_t: String, payload: Dictionary, sender_peer: int, env: Dictionary) -> void:
	var src := int(payload.get("source", -1))
	if not _validate_net_actor(sender_peer, env, src):
		return
	var target := int(payload.get("target", 0))
	var amount := float(payload.get("amount", 0.0))
	var wall_dmg := float(payload.get("wall_dmg", 0.0))
	if target > 0 and (target < 1 or target > MAX_PLAYERS or target == src or (target % 2) == (src % 2)):
		return
	if amount < 0.0 or amount > MAX_NET_DAMAGE or wall_dmg < 0.0 or wall_dmg > MAX_NET_WALL_DAMAGE:
		return
	if (amount > 0.0 or wall_dmg > 0.0) and not _check_dmg_rate(src):
		return
	var origin = payload.get("origin", Vector3.ZERO)
	if not (origin is Vector3):
		origin = Vector3.ZERO
	if (origin as Vector3).distance_to(_body_pos_for_pid(src)) > 60.0:
		return
	combat_hit(src, target, amount, str(payload.get("weapon", "")), origin, int(payload.get("wall_id", 0)), wall_dmg)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_sync_rematch() -> void:
	if not is_inside_tree(): return
	restart_match()


func restart_match() -> void:
	ensure_roster()
	_is_over = false
	_last_winner = -1
	for pid in _health.keys():
		_health[pid] = max_health
		_scores[pid] = 0
		health_changed.emit(pid, max_health, max_health)
	scores_changed.emit(_scores.duplicate())
	is_3d_mode = true
	_warned_this_cycle = false
	set_round_state(ROUND_PLAYING)
	_broadcast_round_state()
	mode_changed.emit(true)
	_start_random_timer()
	match_restarted.emit()


func pop_weapon_name(player_id: int, weapon_name: String) -> void:
	weapon_changed.emit(player_id, weapon_name)


# Debug: force an immediate swap. Bind the "force_swap" action in the Input Map.
func _unhandled_input(event: InputEvent) -> void:
	if _is_over:
		return
	if event.is_action_pressed("force_swap"):
		if is_3d_mode:
			for p2 in get_tree().get_nodes_in_group("p2_body_3d"):
				if p2 is Node3D and not bool(p2.get("is_idle_clone")):
					for w in get_tree().get_nodes_in_group("glue_walls"):
						if w is Node3D and is_instance_valid(w) and not bool(w.get("_ending")) and (p2 as Node3D).global_position.distance_to(w.global_position) < 4.5:
							return
		timer.stop()
		_warning_timer.stop()
		swap_dimension()


# ── Micro-profiler (used by Main.gd --bench) ─────────────────────────────────
# prof_add(key, t0) accumulates microseconds when prof_on; prof_line() renders
# the totals sorted (milliseconds) so the bench hook can print per-system cost.
var prof_on: bool = false
var prof: Dictionary = {}

func prof_add(k: String, t0: int) -> void:
	if prof_on:
		prof[k] = float(prof.get(k, 0.0)) + float(Time.get_ticks_usec() - t0)

func prof_line() -> String:
	var ks: Array = prof.keys()
	ks.sort_custom(func(a, b): return float(prof[a]) > float(prof[b]))
	var parts: Array = []
	for k in ks:
		parts.append(str(k) + "=" + str(snappedf(float(prof[k]) / 1000.0, 0.01)))
	return " ".join(parts)
