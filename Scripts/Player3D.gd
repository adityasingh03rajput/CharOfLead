extends CharacterBody3D
## Player3D — thin orchestrator.
## Systems: SkeletonBuilder · AnimationLayers · WalkCycle · WeaponFactory
##          SpineController · HeadController · FootIK · SecondaryMotion
##          AudioController · CosmeticSystem

const _SkelScript   = preload("res://Scripts/SkeletonBuilder.gd")
const _AnimScript   = preload("res://Scripts/AnimationLayers.gd")
const _WalkScript   = preload("res://Scripts/WalkCycle.gd")
const _WpnScript    = preload("res://Scripts/WeaponFactory.gd")
const _DataScript   = preload("res://Scripts/HumanData.gd")
const _SpineScript  = preload("res://Scripts/SpineController.gd")
const _HeadScript   = preload("res://Scripts/HeadController.gd")
const _FootScript   = preload("res://Scripts/FootIK.gd")
const _SecScript    = preload("res://Scripts/SecondaryMotion.gd")
const _AudioScript  = preload("res://Scripts/AudioController.gd")
const _CosScript    = preload("res://Scripts/CosmeticSystem.gd")
const _ShieldScript  = preload("res://Scripts/AegisShield.gd")
const _AntScript     = preload("res://Scripts/AntManPowers.gd")
const _GlueScript    = preload("res://Scripts/GlueWall.gd")
const GLUE_COOLDOWN   := 1.0   # Free Fire-style: short throw delay - the 3-wall cap is the real limit
const GLUE_MAX_WALLS  := 3
const GLUE_PLACE_DIST := 3.2   # the wall pops up this far in FRONT of Blue, facing his view
const GLUE_MIN_DIST   := 1.5   # preview: camera pitched down -> right at Blue's feet
const GLUE_MAX_DIST   := 6.0   # preview: camera pitched up -> max throw range
const GLUE_THROW_TIME := 0.20  # quick grenade arc from hand to the locked preview spot

# Weapon indices — mirrors WeaponFactory.Weapon enum
const WPN_PISTOL  = 0
const WPN_RIFLE   = 1
const WPN_SHOTGUN = 2
const WPN_BOMB    = 3

@export var player_id:     int   = 1
@export var is_hunter:     bool  = false
var ai_controller:        Node  = null
## True on the peer that owns this player (or in offline 2P/split-screen).
var is_local: bool = true
## Latest authoritative input packet received over NetBus for this body.
var _net_inp: Dictionary = {}
## Snapshot transform target for remote (non-authority) bodies.
var _snap_pos: Vector3 = Vector3.ZERO
var _snap_vel: Vector3 = Vector3.ZERO
var _snap_yaw: float = 0.0
var _snap_valid: bool = false
var _input_seq: int = 0
var _pending_clone_pos: Variant = null
@export var walk_speed:    float = 4.5
@export var run_speed:     float = 8.0
@export var gravity:       float = 20.0
@export var jump_velocity: float = 8.0
@export var turn_speed:    float = 10.0

# ── Movement constants ────────────────────────────────────────────────────────
const ACCEL_GROUND := 28.0
const DECEL_GROUND := 22.0
const ACCEL_AIR    := 8.0
const DECEL_AIR    := 3.0
const COYOTE_TIME  := 0.12
const JUMP_BUFFER  := 0.12

# ── Runtime state ─────────────────────────────────────────────────────────────
var _is_dead:       bool  = false
var _has_won:       bool  = false
var _is_prone:      bool  = false
var _melee_t:       float = 0.0
var _visual_yaw:    float = 0.0
# Latched camera basis for human P2 while the camera auto-chases Blue: the heading
# is captured when the numpad direction changes so the follow cannot curve his path.
var _cam_ref_on:     bool = false
var _cam_ref_yaw:    float = 0.0
var _cam_ref_dir:    Vector2 = Vector2.ZERO
var _cam_ref_serial: int = -1
var _coyote_timer:  float = 0.0
var _jump_buffer:   float = 0.0
var _on_floor_last: bool  = false
var _last_health:   float = 100.0
var glue_t:         float = 0.0   # > 0 while standing in Blue's Glue Wall (speed cut)
var _glue_cd:       float = 0.0
var glue_smart_throw: bool = false   # F6 toggle: one-tap instant deploy (FF Smart Throw)
var _glue_preview: Node3D = null
var _glue_previewing: bool = false
var _glue_target_pos: Vector3 = Vector3.ZERO
var _glue_target_yaw: float = 0.0
var _glue_grenade: Node3D = null
var _glue_hand_grenade: MeshInstance3D = null
var _glue_throwing: bool = false
var _glue_held: bool = false
var _cross_arena_portal_used: bool = false
var _portal_cd: float = 0.0
var _portal_busy: bool = false
var _o_prev: bool = false
var _k1_prev: bool = false
var _k2_prev: bool = false
var _f6_prev: bool = false


func reset_state(spawn_pos: Vector3) -> void:
	_is_dead = false
	_has_won = false
	_is_prone = false
	_melee_t = 0.0
	_last_health = 100.0
	_flying = false
	_boosting = false
	_flight_t = 0.0
	_r_prev = false
	_implant_cd = 0.0
	glue_t = 0.0
	_glue_cd = 0.0
	_cancel_glue_preview()
	_glue_held = false
	_glue_throwing = false
	if _glue_grenade != null and is_instance_valid(_glue_grenade):
		_glue_grenade.queue_free()
	_glue_grenade = null
	if _glue_hand_grenade != null and is_instance_valid(_glue_hand_grenade):
		_glue_hand_grenade.visible = false
	_f6_prev = Input.is_physical_key_pressed(KEY_F6)
	_atk_prev.clear()
	_ant_prev.clear()
	_l_prev = false
	_f5_prev = false
	set_physics_process(true)
	if _ant and is_instance_valid(_ant) and _ant.has_method("reset_state"):
		_ant.call("reset_state")

	if _rig():
		_rig().rotation = Vector3.ZERO
		_rig().position = Vector3.ZERO

	if _skeleton:
		var j: Dictionary = _skeleton.get("joints")
		for key in j:
			if j[key] is Node3D:
				(j[key] as Node3D).rotation = Vector3.ZERO

	global_position = spawn_pos
	velocity = Vector3.ZERO
	if _weapon and _weapon.has_method("set_weapon"):
		_weapon.call("set_weapon", 0)
	if _weapon and _weapon.has_method("clear_all"):
		_weapon.call("clear_all")
	if _shield and is_instance_valid(_shield) and _shield.has_method("reset_state"):
		_shield.call("reset_state")

# ── Body-Hopping (P2) ─────────────────────────────────────────────────────────
var is_idle_clone: bool = false
var in_mech: bool = false
var clone_number:  int  = 0
static var active_clones:  Array = []
static var clone_counter:  int   = 0
var _selector_ui: CanvasLayer

# ── Input action strings ──────────────────────────────────────────────────────
# Only two physical action layouts exist (P1 = AEGIS keyboard, P2 = numpad);
# extra online players pick the layout for their parity (odd = P1, even = P2).
@onready var _act_up:    String = "p%d_up"    % _key_slot()
@onready var _act_down:  String = "p%d_down"  % _key_slot()
@onready var _act_left:  String = "p%d_left"  % _key_slot()
@onready var _act_right: String = "p%d_right" % _key_slot()
@onready var _act_jump:  String = "p%d_jump"  % _key_slot()
@onready var _act_fire:  String = "p%d_fire"  % _key_slot()


func _key_slot() -> int:
	return 1 if (player_id % 2 == 1) else 2


func _refresh_is_local() -> void:
	is_local = (not NetworkManager.is_online) or NetworkManager.local_pid() == player_id

# ── Sub-systems (Node3D to avoid class_name resolution at script-load time) ───
var _skeleton:  Node3D
var _anim:      Node3D
var _walk:      Node3D
var _weapon:    Node3D
var _spine:     Node3D
var _head_ctrl: Node3D
var _foot_ik:   Node3D
var _secondary: Node3D
var _audio:     Node3D
var _cosmetic:  Node3D
var _suit:      Node3D
var _shield:    Node3D
var _ant:       Node3D

# AEGIS attack-key edge tracking (P1) and shield-key edges (P2)
var _atk_prev: Dictionary = {}
var _ant_prev: Dictionary = {}
var _l_prev:   bool = false
var _f5_prev:  bool = false

# ── Iron Man flight (Player 1) ────────────────────────────────────────────────
const FLY_SPEED        := 9.0
const FLY_BOOST_SPEED  := 20.0
const FLY_ACCEL        := 26.0
const FLY_DRAG         := 7.0
const FLY_RISE         := 7.5
const FLY_SINK         := 7.0
const FLY_VERT_ACCEL   := 24.0
const FLY_MAX_ALTITUDE := 42.0
const FLY_LAUNCH_KICK  := 9.5
var _is_iron_man: bool = false
var _flying:      bool = false
var _boosting:    bool = false
var _flight_t:    float = 0.0
var _r_prev:      bool = false

# ── AEGIS air maneuvers (P1, in flight) — ported from AEGIS aero.js / stunts.js ──
#   V ............... front flip (somersault); on foot it launches into flight
#   A / D + V ....... corkscrew (barrel roll that shifts the flight path sideways)
#   U ............... vertical loop (full circle, levels out)
#   Z ............... reversal (180° turn, 1 s lockout shared with dash)
#   B ............... air dash (0.29 s burst)
#   Alt (hold) ...... drift (air brake / slidey banked turns)
const AERO_DASH_SPEED  := 52.0
const AERO_FLIP_LIFT   := 5.0
const AERO_CORK_SIDE   := 3.5
const AERO_CORK_WAVE   := 0.36
const AERO_CORK_LIFT   := 0.7
const AERO_REV_LIFT    := 7.5
var _lean_x:      float   = 0.0
var _roll_z:      float   = 0.0
var _mv_mode:     String  = ""
var _mv_t:        float   = 0.0
var _mv_span:     float   = 0.0
var _mv_side:     int     = 1
var _mv_radius:   float   = 0.0
var _mv_travel:   float   = 0.0
var _mv_axis:     Vector3 = Vector3.ZERO
var _mv_right:    Vector3 = Vector3.ZERO
var _mv_dash:     Vector3 = Vector3.ZERO
var _mv_a:        float   = 0.0
var _mv_delay:    float   = 0.0
var _mv_ang:      float   = 0.0
var _mv_drift:    float   = 0.0
var _mv_pitch:    float   = 0.0
var _mv_roll:     float   = 0.0
var _mv_v_prev:   bool    = false
var _mv_u_prev:   bool    = false
var _mv_z_prev:   bool    = false
var _mv_b_prev:   bool    = false

# Body-hop clone planting (P2 in 3D) cooldown.
var _implant_cd:  float = 0.0


func _ready() -> void:
	_refresh_is_local()
	add_to_group("p%d_body_3d" % player_id)
	if NetworkManager:
		if not NetworkManager.is_registered_netbus_handler("input"):
			NetworkManager.register_handler("input", _on_netbus_input)
		if not NetworkManager.is_registered_netbus_handler("clone_plant"):
			NetworkManager.register_handler("clone_plant", _on_netbus_clone_plant)


	var data: Resource = _DataScript.new()
	data.team_color = Color(0.85, 0.15, 0.15) if player_id == 1 else Color(0.2, 0.4, 0.95)
	data.player_id  = player_id
	data.is_hunter  = is_hunter
	_is_iron_man = (player_id == 1)
	# Both 3D fighters wear Iron Man armour: P1 hot-rod red/gold, P2 the blue/steel
	# "Blue Iron Man" suit. `_is_iron_man` stays P1-only (it gates the repulsor flight).
	data.is_iron_man = true
	data.suit_palette = 0 if player_id == 1 else 1

	_weapon = _WpnScript.new()
	_weapon.call("init", self, player_id)
	add_child(_weapon)

	# P2 gets the AEGIS defensive / shield kit (Aegis Field, Guard/Parry, Evade).
	# AI-driven clones get the shield too (GameManager._live_p2_kit ignores idle
	# clones, so their shield never soaks hits meant for real Blue).
	if player_id == 2 and (not is_idle_clone or ai_controller != null):
		_shield = _ShieldScript.new()
		_shield.name = "AegisShield"
		add_child(_shield)
		_shield.call("init", self)
		if not is_idle_clone:
			# Real P2 also carries the ANT-MAN Pym Particle kit in 3D.
			_ant = _AntScript.new()
			_ant.name = "AntManPowers"
			add_child(_ant)
			_ant.call("init", self)

	_skeleton = _SkelScript.new()
	add_child(_skeleton)
	_skeleton.call("build", data, _weapon if is_hunter else null)
	_suit = _skeleton.get("suit") as Node3D

	_walk = _WalkScript.new()
	add_child(_walk)
	_walk.call("init", self, _skeleton.get("rig"))

	_anim = _AnimScript.new()
	add_child(_anim)
	_anim.call("init", self, _skeleton, _walk, _weapon, player_id)

	# Phase 12 — Spine Controller
	_spine = _SpineScript.new()
	add_child(_spine)
	_spine.call("init", self, _skeleton, player_id)

	# Phase 13 — Head Controller
	_head_ctrl = _HeadScript.new()
	add_child(_head_ctrl)
	_head_ctrl.call("init", self, _skeleton, player_id)

	# Phase 11 — Foot IK
	_foot_ik = _FootScript.new()
	add_child(_foot_ik)
	_foot_ik.call("init", self, _skeleton)

	# Phase 14 — Secondary Motion
	_secondary = _SecScript.new()
	add_child(_secondary)
	_secondary.call("init", self, _skeleton)

	# Phase 16 — Audio Controller
	_audio = _AudioScript.new()
	add_child(_audio)
	_audio.call("init", self, player_id)

	# Phase 20 — Cosmetic System
	_cosmetic = _CosScript.new()
	add_child(_cosmetic)
	_cosmetic.call("init", _skeleton)

	# Warn about any null subsystems — helps diagnose init failures
	for _pair in [["_skeleton", _skeleton], ["_walk", _walk], ["_anim", _anim],
			["_spine", _spine], ["_head_ctrl", _head_ctrl], ["_foot_ik", _foot_ik],
			["_secondary", _secondary], ["_audio", _audio]]:
		if _pair[1] == null:
			push_warning("Player3D P%d: subsystem '%s' is null after _ready()" % [player_id, _pair[0]])

	# Sync spawn rotation into visual rig
	_visual_yaw = rotation.y
	var rig: Node3D = _skeleton.get("rig") if _skeleton else null
	if rig: rig.rotation.y = _visual_yaw
	rotation.y = 0.0

	if is_hunter:
		_weapon.call("set_weapon", WPN_PISTOL)

	if not is_idle_clone:
		if GameManager:
			GameManager.player_died.connect(_on_player_died)
			GameManager.game_over.connect(_on_game_over)
			GameManager.health_changed.connect(_on_health_changed)
			_last_health = GameManager.get_health(player_id)
		if player_id == 2:
			active_clones.clear()
			clone_counter = 0
			_build_selector_ui()
	else:
		var lbl := Label3D.new()
		lbl.text             = str(clone_number)
		lbl.pixel_size       = 0.015
		lbl.billboard        = BaseMaterial3D.BILLBOARD_ENABLED
		lbl.position         = Vector3(0, 2.2, 0)
		lbl.modulate         = Color.WHITE
		lbl.outline_modulate = Color.BLACK
		lbl.font_size        = 100
		add_child(lbl)


# ── Helper called by WeaponFactory to snap visual yaw on fire ─────────────────
func _sync_visual_yaw(yaw: float) -> void:
	_visual_yaw = yaw
	var rig: Node3D = (_skeleton.get("rig") as Node3D) if (_skeleton and is_instance_valid(_skeleton)) else null
	if rig: rig.rotation.y = _visual_yaw


# ── Convenience accessors to avoid repeated get() calls ──────────────────────
func _rig() -> Node3D:
	if _skeleton and is_instance_valid(_skeleton):
		return _skeleton.get("rig") as Node3D
	return null


## Ant-Man: base visual scale for the rig (1.0 = normal, 0.24 = tiny, 2.7 = giant).
func _size_vec() -> Vector3:
	if _ant and is_instance_valid(_ant):
		return Vector3.ONE * float(_ant.call("visual_scale"))
	return Vector3.ONE


func _size_jump_mult() -> float:
	if _ant and is_instance_valid(_ant):
		return float(_ant.call("jump_mult"))
	return 1.0


## AEGIS camera uses this as the chest-pivot height so shrinking / growing keeps
## the view locked to the body instead of staring over the tiny or giant head.
func body_eye_height() -> float:
	return 1.34 * float(_size_vec().x)


## Blue body-hop lands in an idle clone shell that was built without the P2 kits.
## Give the new body its shield + Ant-Man powers so hopping never drops them.
func _ensure_p2_kits() -> void:
	if player_id != 2 or is_idle_clone:
		return
	if _shield == null or not is_instance_valid(_shield):
		_shield = _ShieldScript.new()
		_shield.name = "AegisShield"
		add_child(_shield)
		_shield.call("init", self)
	if _ant == null or not is_instance_valid(_ant):
		_ant = _AntScript.new()
		_ant.name = "AntManPowers"
		add_child(_ant)
		_ant.call("init", self)


# ====================================================================
# PHYSICS / INPUT
# ====================================================================
func _physics_process(delta: float) -> void:
	var __pt := Time.get_ticks_usec()
	_physics_process_prof(delta)
	GameManager.prof_add("p3d", __pt)


## Build a world-space virtual input packet from this peer's real keyboard/mouse.
## The exact same dictionary schema is consumed by AIController virtual inputs
## and by NetBus "input" messages on the authoritative peer.
func _gather_local_input() -> Dictionary:
	var slot := _key_slot()
	var cam := get_viewport().get_camera_3d()
	var cf := Vector3(0.0, 0.0, -1.0)
	var cr := Vector3(1.0, 0.0, 0.0)
	if cam:
		cf = -cam.global_transform.basis.z
		cr =  cam.global_transform.basis.x
		cf.y = 0.0
		if cf.length_squared() < 0.001: cf = cam.global_transform.basis.y; cf.y = 0.0
		cf = cf.normalized()
		cr.y = 0.0; cr = cr.normalized()
	var raw_dir := Input.get_vector(_act_left, _act_right, _act_up, _act_down)
	# Camera-relative local input becomes a world-space XZ vector for all consumers.
	var world_dir := Vector2(cr.x * raw_dir.x + cf.x * -raw_dir.y, cr.z * raw_dir.x + cf.z * -raw_dir.y)
	if world_dir.length() > 1.0: world_dir = world_dir.normalized()

	var is_prone := GameManager.is_bound_pressed("p1_prone") if slot == 1 else GameManager.is_bound_pressed("p2_prone")
	var inp: Dictionary = {
		"move": world_dir,
		"run": _get_run_input(),
		"crouch": _get_crouch_input(),
		"prone": is_prone,
		"jump": Input.is_action_just_pressed(_act_jump),
		"fly_toggle": false,
		"fly": false,
		"rise": 0.0,
		"sink": 0.0,
		"lmb": GameManager.is_bound_pressed("p1_primary"),
		"rmb": GameManager.is_bound_pressed("p1_beam"),
		"flame": GameManager.is_bound_pressed("p1_jets"),
		"press": "",
		"melee": false,
		"upper": false,
		"guard": false,
		"dodge": false,
		"dodge_back": false,
		"field": false,
		"ant": "",
		"implant_clone": _pending_clone_pos,
		"body_hop": 0,
		"cam_yaw": atan2(cf.x, cf.z),
		"drift": Input.is_physical_key_pressed(KEY_ALT),
	}
	_pending_clone_pos = null

	# AEGIS shield keys (3D, unarmed defender): P1 K/L/5, P2 KP_DIVIDE/MULTIPLY/SUBTRACT
	if _shield and is_instance_valid(_shield) and not _is_dead and ai_controller == null \
			and GameManager and not GameManager.is_armed(player_id) and not bool(_shield.get("manual_controls")):
		var k_guard: int = GameManager.get_bound_key("p1_guard", KEY_K) if slot == 1 else GameManager.get_bound_key("p2_guard", KEY_KP_DIVIDE)
		var k_dodge: int = GameManager.get_bound_key("p1_dodge", KEY_L) if slot == 1 else GameManager.get_bound_key("p2_dodge", KEY_KP_MULTIPLY)
		var k_field: int = GameManager.get_bound_key("p1_field", KEY_5) if slot == 1 else GameManager.get_bound_key("p2_field", KEY_KP_SUBTRACT)
		inp["guard"] = Input.is_physical_key_pressed(k_guard)
		var l_down: bool = Input.is_physical_key_pressed(k_dodge)
		if l_down and not _l_prev:
			inp["dodge"] = true
			inp["dodge_back"] = GameManager.is_bound_pressed("p1_down") if slot == 1 else GameManager.is_bound_pressed("p2_down")
		_l_prev = l_down
		var f_down: bool = Input.is_physical_key_pressed(k_field)
		if f_down and not _f5_prev:
			inp["field"] = true
		_f5_prev = f_down

	# Ant-Man controls (P2 / Blue, 3D): KP 7 shrink, KP 9 giant, KP 0 Pym Stomp.
	if player_id == 2 and not _is_dead and ai_controller == null and GameManager \
			and GameManager.is_3d_mode and not GameManager.is_armed(2) \
			and _ant and is_instance_valid(_ant) and not bool(_ant.get("manual_controls")):
		var ra: bool = GameManager.is_bound_pressed("p2_shrink")
		if ra and not bool(_ant_prev.get("r", false)):
			inp["ant"] = "shrink"
		_ant_prev["r"] = ra
		var ta: bool = GameManager.is_bound_pressed("p2_giant")
		if ta and not bool(_ant_prev.get("t", false)):
			inp["ant"] = "giant"
		_ant_prev["t"] = ta
		var ga: bool = GameManager.is_bound_pressed("p2_stomp")
		if ga and not bool(_ant_prev.get("g", false)):
			inp["ant"] = "stomp"
		_ant_prev["g"] = ga

	# Iron Man repulsor flight toggle + vertical thrust
	if _is_iron_man and not _is_dead and not _has_won:
		var r_down: bool = GameManager.is_bound_pressed("p1_fly")
		if r_down and not _r_prev:
			inp["fly_toggle"] = true
		_r_prev = r_down
	if GameManager.is_bound_pressed("p1_jump"): inp["rise"] = 1.0
	if GameManager.is_bound_pressed("p1_descend") or Input.is_physical_key_pressed(KEY_CTRL): inp["sink"] = 1.0

	# Body-Hop selector (P2): hold KP_ADD + press 1-9
	if player_id == 2 and not is_idle_clone and not _is_dead \
			and GameManager and not GameManager.is_armed(2):
		if GameManager.is_bound_pressed("p2_hop_mod"):
			if _selector_ui and not _selector_ui.visible:
				_selector_ui.visible = true
				Engine.time_scale = 0.1
			for i in range(1, 10):
				if Input.is_physical_key_pressed(KEY_0 + i):
					inp["body_hop"] = i
					break
		else:
			if _selector_ui and _selector_ui.visible:
				_selector_ui.visible = false
				Engine.time_scale = 1.0

	# Iron Man AEGIS attack kit (armed in 3D)
	if is_hunter and GameManager and GameManager.is_armed(player_id) and not _has_won \
			and GameManager.is_3d_mode and not _is_dead and not is_prone and _weapon and is_instance_valid(_weapon):
		var hop_mod: bool = GameManager.is_bound_pressed("p2_hop_mod")
		for pair in [["p1_core", "chest"], ["p1_salvo", "salvo"], ["p1_sweep", "sweep"],
				["p1_shock", "shock"], ["p1_fracture", "fracture"], ["p1_slam", "slam"], ["p1_bomb", "bomb"]]:
			var cid: String = String(pair[0])
			var down: bool = GameManager.is_bound_pressed(cid) and not hop_mod
			if down and not bool(_atk_prev.get(cid, false)):
				inp["press"] = String(pair[1])
			_atk_prev[cid] = down

	# Melee (J for P1 layout; fire action / KP 3 for P2 layout)
	var m_down: bool = false
	if slot == 1:
		m_down = GameManager.is_bound_pressed("p1_melee")
	else:
		m_down = Input.is_action_just_pressed(_act_fire) or Input.is_physical_key_pressed(KEY_KP_3)
	if m_down:
		inp["melee"] = true

	_input_seq += 1
	inp["seq"] = _input_seq
	return inp


func _physics_process_prof(delta: float) -> void:
	if in_mech or (has_meta("in_vehicle") and bool(get_meta("in_vehicle"))):
		velocity = Vector3.ZERO
		return
	_refresh_is_local()
	if NetworkManager.is_online and not is_multiplayer_authority():
		_apply_snapshot_transform(delta)
		_remote_anim(delta)
		return

	# ── Virtual input: AIController on authority, else local input, else NetBus ──
	var ai_inp: Dictionary = {}
	if ai_controller != null and is_instance_valid(ai_controller) and ai_controller.has_method("get_virtual_input_3d"):
		ai_inp = ai_controller.call("get_virtual_input_3d")
	if ai_inp.is_empty():
		if is_local and not is_idle_clone and (not NetworkManager.is_online or NetworkManager.is_authority(player_id)):
			ai_inp = _gather_local_input()
			if NetworkManager.is_online and NetworkManager.is_game_started:
				NetworkManager.send_to_authority("input", {"pid": player_id, "inp": ai_inp})
		elif NetworkManager.is_online and not is_idle_clone:
			ai_inp = _net_inp
	var is_ai: bool = not ai_inp.is_empty()

	if _weapon and is_instance_valid(_weapon):
		_weapon.call("tick", delta)
	if _shield and is_instance_valid(_shield):
		_shield.call("tick", delta)
		if not _is_dead and ai_controller == null and GameManager and not GameManager.is_armed(player_id) \
				and not bool(_shield.get("manual_controls")):
			_shield.call("set_guard", bool(ai_inp.get("guard", false)))
			if bool(ai_inp.get("dodge", false)):
				_shield.call("try_dodge", bool(ai_inp.get("dodge_back", false)))
			if bool(ai_inp.get("field", false)):
				_shield.call("try_field")
	if _ant and is_instance_valid(_ant):
		_ant.call("tick", delta)
		if not _is_dead and not _has_won:
			var ai_ant: String = String(ai_inp.get("ant", ""))
			if ai_ant != "":
				_ant.call("command", ai_ant)
				if ai_controller != null and ai_controller.has_method("ack_oneshot_3d"):
					ai_controller.call("ack_oneshot_3d")

	# Glue hold-preview / grenade arc / cancel stay strictly LOCAL to this peer
	# (they use the local camera and never go through the virtual input channel).
	if is_local and ai_controller == null and not _is_dead \
			and _ant and is_instance_valid(_ant) and GameManager \
			and GameManager.is_3d_mode and not GameManager.is_armed(2):
		_update_glue_input()

	if _melee_t > 0.0: _melee_t -= delta
	if _implant_cd > 0.0: _implant_cd -= delta
	if glue_t > 0.0: glue_t = maxf(glue_t - delta, 0.0)
	if _glue_cd > 0.0: _glue_cd -= delta
	if _portal_cd > 0.0: _portal_cd = maxf(_portal_cd - delta, 0.0)

	var on_floor := is_on_floor()
	var ai_oneshot: bool = false

	# ── Iron Man: repulsor flight toggle ─────────────────────────────────────────
	if _is_iron_man and not _is_dead and not _has_won:
		if bool(ai_inp.get("fly", false)) or bool(ai_inp.get("fly_toggle", false)):
			_set_flying(not _flying, on_floor)
			if ai_controller != null:
				ai_oneshot = true
	if _flying:
		_flight_t += delta

	# ── Body-Hop selector resolution (authoritative peer) ────────────────────────
	var hop_num := int(ai_inp.get("body_hop", 0))
	if hop_num > 0 and player_id == 2 and not is_idle_clone and not _is_dead \
			and GameManager and not GameManager.is_armed(2):
		_try_body_hop(hop_num)
		if _is_dead or is_idle_clone:
			return

	# ── Idle clone: gravity only, idle pose (AI clones use the movement pipeline) ─
	if is_idle_clone and not is_ai:
		velocity.y = maxf(velocity.y - gravity * delta, -40.0) if not on_floor else 0.0
		velocity.x = 0.0
		velocity.z = 0.0
		move_and_slide()
		var rig_yaw2 := (_rig().rotation.y if _rig() else 0.0)
		var tp2 = _anim.call("compute", delta, false, false, false, false,
			false, false, 0.0, _visual_yaw, rig_yaw2) if (_anim and is_instance_valid(_anim)) else {}
		if not tp2 is Dictionary: tp2 = {}
		if _head_ctrl and is_instance_valid(_head_ctrl):
			_head_ctrl.call("contribute", tp2, delta, false, false, false, rig_yaw2)
		if _secondary and is_instance_valid(_secondary):
			_secondary.call("contribute", tp2, delta)
		if _anim and is_instance_valid(_anim):
			_anim.call("apply_pose", tp2, delta)
		return

	# ── Coyote + jump buffer ──────────────────────────────────────────────────
	if on_floor:
		_coyote_timer = COYOTE_TIME
	elif _coyote_timer > 0.0:
		_coyote_timer -= delta

	if bool(ai_inp.get("jump", false)):
		_jump_buffer = JUMP_BUFFER
	elif _jump_buffer > 0.0:
		_jump_buffer -= delta

	if not on_floor and not _flying:
		velocity.y = maxf(velocity.y - gravity * delta, -40.0)

	# ── Jump ──────────────────────────────────────────────────────────────────
	if _jump_buffer > 0.0 and _coyote_timer > 0.0 and not _has_won and not _flying:
		velocity.y    = jump_velocity * _size_jump_mult()
		_jump_buffer  = 0.0
		_coyote_timer = 0.0
		if _rig(): _rig().scale = _size_vec() * Vector3(0.82, 1.25, 0.82)

	# ── Landing squash ────────────────────────────────────────────────────────
	if not _on_floor_last and on_floor:
		if _rig(): _rig().scale = _size_vec() * Vector3(1.18, 0.78, 1.18)
	if _rig():
		_rig().scale = _rig().scale.lerp(_size_vec(), 12.0 * delta)
	_on_floor_last = on_floor

	# ── Input (virtual: local human / AI / NetBus remote) ───────────────────────
	var is_running := bool(ai_inp.get("boost", false)) or bool(ai_inp.get("run", false))
	var is_crouching := bool(ai_inp.get("crouch", false))
	_is_prone = bool(ai_inp.get("prone", false))

	# ── Iron Man AEGIS attack kit (armed in 3D) ───────────────────────────
	if is_hunter and GameManager and GameManager.is_armed(player_id) and not _has_won \
			and GameManager.is_3d_mode \
			and not _is_dead and not _is_prone and _weapon and is_instance_valid(_weapon):
		var ai_press: String = String(ai_inp.get("press", ""))
		_weapon.call("set_controls",
			bool(ai_inp.get("lmb", false)),
			bool(ai_inp.get("rmb", false)),
			bool(ai_inp.get("flame", false)), ai_press)
		if ai_press != "" and ai_controller != null:
			ai_oneshot = true
	else:
		if _weapon and is_instance_valid(_weapon) and _weapon.has_method("clear_controls"):
			_weapon.call("clear_controls")

	# Melee
	var melee_pressed := bool(ai_inp.get("melee", false))
	if melee_pressed:
		ai_oneshot = true
	if melee_pressed and _melee_t <= 0.0 and on_floor and not _is_dead and not _has_won:
		_melee_t = 0.4
		if _ant and is_instance_valid(_ant) and GameManager and GameManager.is_3d_mode \
				and not GameManager.is_armed(2):
			# Blue's 3D melee is the Ant-Man embiggened punch (size-scaled).
			_ant.call("try_punch", bool(ai_inp.get("upper", false)))
		else:
			_weapon.call("do_melee", _rig(), bool(ai_inp.get("upper", false)))

	# Speed
	var top_speed: float
	_boosting = _flying and is_running
	if _flying:        top_speed = FLY_BOOST_SPEED if is_running else FLY_SPEED
	elif _is_prone:    top_speed = walk_speed * 0.2
	elif is_crouching: top_speed = walk_speed * 0.45
	elif is_running:   top_speed = run_speed
	else:              top_speed = walk_speed
	if _ant and is_instance_valid(_ant):
		top_speed *= float(_ant.call("move_mult"))
		if glue_t > 0.0:
			top_speed *= 0.30
			_boosting = false

	# ── Virtual movement / aiming (world space) ─────────────────────────────────
	var input_dir: Vector2 = ai_inp.get("move", Vector2.ZERO)
	var ai_fire := bool(ai_inp.get("fire", false)) or bool(ai_inp.get("lmb", false)) or bool(ai_inp.get("rmb", false))
	var ai_yaw := float(ai_inp.get("cam_yaw", 0.0))
	if int(ai_inp.get("weapon", -1)) >= 0 and _weapon and is_instance_valid(_weapon):
		_weapon.call("set_weapon", int(ai_inp["weapon"]))
	if ai_oneshot and ai_controller != null:
		ai_controller.call("ack_oneshot_3d")
		ai_oneshot = false
	var clone_pos = null if is_idle_clone else ai_inp.get("implant_clone", null)
	var glue_pos = ai_inp.get("glue_wall", null)
	if clone_pos != null or hop_num > 0 or glue_pos != null:
		if ai_controller != null and ai_controller.has_method("ack_oneshot_3d"):
			ai_controller.call("ack_oneshot_3d")
	if clone_pos != null:
		_implant_clone(clone_pos)
	if glue_pos != null:
		plant_glue_wall_at(glue_pos)
	# hop_num was handled above before the idle-clone early return.

	var target_vel := Vector3.ZERO
	if not _has_won and is_ai:
		# Virtual inputs are in world space (AI plans directly; local humans are
		# converted from camera-relative in _gather_local_input()).
		if input_dir != Vector2.ZERO:
			var mv3 := Vector3(input_dir.x, 0.0, input_dir.y)
			target_vel = mv3.limit_length(1.0) * top_speed
		var shoot_t_ai: float = float(_weapon.get("shoot_t")) if (_weapon and is_instance_valid(_weapon)) else 0.0
		if ai_fire or shoot_t_ai > 0.0:
			_visual_yaw = lerp_angle(_visual_yaw, ai_yaw + PI, 35.0 * delta)
			if _rig(): _rig().rotation.y = _visual_yaw
		elif input_dir != Vector2.ZERO:
			var ty_ai := atan2(-target_vel.x, -target_vel.z)
			_visual_yaw = lerp_angle(_visual_yaw, ty_ai, turn_speed * delta)
			if _rig(): _rig().rotation.y = lerp_angle(_rig().rotation.y, _visual_yaw, 18.0 * delta)

	# ── Acceleration ──────────────────────────────────────────────────────────
	var rise_in := clampf(float(ai_inp.get("rise", 0.0)) - float(ai_inp.get("sink", 0.0)), -1.0, 1.0)
	if _flying:
		var f_accel: float = FLY_ACCEL if target_vel.length_squared() > 0.01 else FLY_DRAG
		velocity.x = move_toward(velocity.x, target_vel.x, f_accel * delta)
		velocity.z = move_toward(velocity.z, target_vel.z, f_accel * delta)
		var vy_target: float = rise_in * (FLY_RISE if rise_in > 0.0 else FLY_SINK)
		velocity.y = move_toward(velocity.y, vy_target, FLY_VERT_ACCEL * delta)
		if _weapon and is_instance_valid(_weapon) and bool(_weapon.get("slam_diving")):
			velocity.y = -62.0
	else:
		var accel := ACCEL_GROUND if on_floor else ACCEL_AIR
		var decel := DECEL_GROUND if on_floor else DECEL_AIR
		if target_vel.length_squared() > 0.01:
			velocity.x = move_toward(velocity.x, target_vel.x, accel * delta * top_speed)
			velocity.z = move_toward(velocity.z, target_vel.z, accel * delta * top_speed)
		else:
			velocity.x = move_toward(velocity.x, 0.0, decel * delta * top_speed)
			velocity.z = move_toward(velocity.z, 0.0, decel * delta * top_speed)

	# ── Anti-Head-Standing Physical Separation ─────────────────────────────
	var other_pid := 2 if player_id == 1 else 1
	var other_nodes := get_tree().get_nodes_in_group("p%d_body_3d" % other_pid)
	for other in other_nodes:
		if is_instance_valid(other) and other != self:
			var d_xz := Vector2(global_position.x - (other as Node3D).global_position.x, global_position.z - (other as Node3D).global_position.z)
			if d_xz.length() < 0.85:
				var push_dir := d_xz.normalized() if d_xz.length() > 0.05 else Vector2(randf() - 0.5, randf() - 0.5).normalized()
				velocity.x += push_dir.x * 6.0
				velocity.z += push_dir.y * 6.0

	# ── AEGIS air maneuvers (P1 / Iron Man, LOCAL human visuals only) ──
	if _is_iron_man and is_local and ai_controller == null and not _is_dead and not _has_won:
		_aero_update(delta, target_vel, on_floor)

	# ── Locomotion + animation ────────────────────────────────────────────────
	var moving  := input_dir != Vector2.ZERO and not _flying
	var rig_yaw := (_rig().rotation.y if _rig() else 0.0)
	if _walk: _walk.call("advance", delta, moving, is_running and not _flying)

	var tp = {}
	if _anim:
		tp = _anim.call("compute", delta, moving, is_running,
			is_crouching, _is_prone, _is_dead, _has_won, _melee_t, _visual_yaw, rig_yaw)
		if not tp is Dictionary: tp = {}

	if _spine:     _spine.call("contribute", tp, delta, moving, is_running, is_crouching, _is_dead, _has_won)
	if _head_ctrl: _head_ctrl.call("contribute", tp, delta, moving, _is_dead, _has_won, rig_yaw)

	var anim_phase: float = (_walk.get("anim_phase") if _walk else 0.0)
	if _secondary:
		_secondary.call("set_weapon_bob",
			Vector3(sin(anim_phase) * 0.025, cos(anim_phase * 2.0) * 0.015, 0.0))
		_secondary.call("contribute", tp, delta)

	if _anim: _anim.call("apply_pose", tp, delta)
	if _foot_ik: _foot_ik.call("apply", delta)
	if _audio: _audio.call("update", delta, moving, is_running)

	# ── Iron Man flight aftermath: landing, rig lean, thruster FX ──────────────
	if _flying and on_floor and velocity.y <= 0.05 and _flight_t > 0.18 and rise_in <= 0.0:
		_flying = false
		_boosting = false
		if _rig(): _rig().scale = _size_vec() * Vector3(1.12, 0.86, 1.12)
	if _is_iron_man and _rig():
		var lean_target: float = 0.0
		if _flying:
			lean_target = -clampf(Vector2(velocity.x, velocity.z).length() * 0.03 + absf(velocity.y) * 0.012, 0.0, 0.42)
			if _boosting: lean_target -= 0.16
		_lean_x = lerp_angle(_lean_x, lean_target, 6.0 * delta)
		_roll_z = lerp_angle(_roll_z, _mv_roll - _mv_drift * 0.42, minf(1.0, 14.0 * delta))
		_rig().rotation = Vector3(_lean_x + _mv_pitch, _rig().rotation.y, _roll_z)
	if _flying:
		global_position.y = minf(global_position.y, FLY_MAX_ALTITUDE)
	if _weapon and is_instance_valid(_weapon) and bool(_weapon.get("slam_diving")) \
			and (is_on_floor() or global_position.y <= 0.05):
		_weapon.call("slam_impact")
	if _suit and is_instance_valid(_suit):
		_suit.call("set_thrust", _flying, _boosting, Vector2(velocity.x, velocity.z).length())

	# Dodge / back roll i-frame movement (P2 shield kit) drives velocity directly.
	if _shield and is_instance_valid(_shield):
		var dv: Vector3 = _shield.call("dodge_velocity")
		if dv != Vector3.ZERO:
			velocity.x = dv.x
			velocity.z = dv.z

	move_and_slide()


# ── NetBus input / authority intent handlers ──────────────────────────────────
## Whitelist + bounds validation for client-authored virtual inputs (Step 2).
func _sanitize_net_input(raw: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	var pos_keys := ["move"]
	for k in pos_keys:
		if raw.has(k) and raw[k] is Vector2:
			var v: Vector2 = raw[k]
			out[k] = Vector2(clampf(v.x, -1.5, 1.5), clampf(v.y, -1.5, 1.5))
	var vec3_keys := ["aim_dir"]
	for k in vec3_keys:
		if raw.has(k) and raw[k] is Vector3:
			out[k] = (raw[k] as Vector3).limit_length(1.0)
	var bool_keys := ["run", "crouch", "prone", "jump", "fly_toggle", "fly", "lmb", "rmb",
		"flame", "melee", "upper", "guard", "dodge", "dodge_back", "field", "drift"]
	for k in bool_keys:
		if raw.has(k):
			out[k] = bool(raw[k])
	var float_keys := ["rise", "sink", "cam_yaw"]
	for k in float_keys:
		if raw.has(k):
			var f := float(raw[k])
			if is_nan(f) or is_inf(f): f = 0.0
			out[k] = clampf(f, -1000.0, 1000.0)
	for k in ["press", "ant"]:
		if raw.has(k) and str(raw[k]).length() <= 24:
			out[k] = str(raw[k])
	if raw.has("body_hop"):
		out["body_hop"] = clampi(int(raw["body_hop"]), 0, 9)
	if raw.has("weapon"):
		out["weapon"] = clampi(int(raw["weapon"]), -1, 9)
	if raw.has("seq"):
		out["seq"] = int(raw["seq"])
	var one_shots := ["implant_clone", "glue_wall", "clone_pos"]
	for k in one_shots:
		if raw.has(k) and raw[k] is Vector3:
			var p: Vector3 = raw[k]
			out[k] = Vector3(clampf(p.x, -13.0, 13.0), clampf(p.y, -2.0, 12.0), clampf(p.z, -13.0, 13.0))
	return out


func _valid_net_actor(sender_peer: int, envelope: Dictionary) -> bool:
	if not NetworkManager or not NetworkManager.is_server_authority():
		return false
	if int(envelope.get("pid", -1)) != player_id:
		return false
	if NetworkManager.is_online and NetworkManager.get_pid_for_peer(sender_peer) != player_id:
		return false
	return true


func _on_netbus_input(_t: String, payload: Dictionary, sender_peer: int, envelope: Dictionary) -> void:
	if is_local or is_idle_clone or not _valid_net_actor(sender_peer, envelope):
		return
	var pid := int(payload.get("pid", int(envelope.get("pid", -1))))
	if pid != player_id:
		return
	if payload.get("inp", {}) is Dictionary:
		_net_inp = _sanitize_net_input(payload["inp"] as Dictionary)


func _on_netbus_clone_plant(_t: String, payload: Dictionary, sender_peer: int, envelope: Dictionary) -> void:
	if is_idle_clone or not _valid_net_actor(sender_peer, envelope):
		return
	if int(payload.get("pid", int(envelope.get("pid", -1)))) != player_id:
		return
	var pos = payload.get("pos", null)
	if pos is Vector3 and (pos as Vector3).distance_to(global_position) <= 12.0:
		_implant_clone_at(pos)


func _remote_anim(delta: float) -> void:
	var moving  := velocity.length_squared() > 0.5
	var running := velocity.length() > walk_speed + 0.5
	var rig_yaw := (_rig().rotation.y if _rig() else 0.0)
	if _walk: _walk.call("advance", delta, moving, running)
	var tp = {}
	if _anim:
		tp = _anim.call("compute", delta, moving, running,
				false, false, _is_dead, _has_won, 0.0, _visual_yaw, rig_yaw)
		if not tp is Dictionary: tp = {}
	if _spine:     _spine.call("contribute", tp, delta, moving, running, false, _is_dead, _has_won)
	if _head_ctrl: _head_ctrl.call("contribute", tp, delta, moving, _is_dead, _has_won, rig_yaw)
	if _secondary: _secondary.call("contribute", tp, delta)
	if _anim:      _anim.call("apply_pose", tp, delta)


## Slot remote transforms into the replicated snapshot sync (Main.gd pushes these
## for every pid in the roster; legacy _net_sync RPC forwards here too).
func apply_net_state(pos: Vector3, vel: Vector3, vis_yaw: float) -> void:
	if not is_inside_tree() or is_multiplayer_authority():
		return
	if not (pos is Vector3) or not (vel is Vector3):
		return
	# Step 2: arena bounds + velocity + teleport sanity clamp.
	var p := Vector3(clampf(pos.x, -13.0, 13.0), clampf(pos.y, -2.0, 26.0), clampf(pos.z, -13.0, 13.0))
	var v: Vector3 = vel
	if v.length() > 60.0:
		v = v.normalized() * 60.0
	var d := p - global_position
	if d.length() > 12.0:
		p = global_position + d.normalized() * 12.0
	_snap_pos = p
	_snap_vel = v
	_snap_yaw = clampf(float(vis_yaw), -1000.0, 1000.0)
	_snap_valid = true


func _apply_snapshot_transform(delta: float) -> void:
	if not _snap_valid:
		return
	var k := 1.0 - exp(-20.0 * delta)
	global_position = global_position.lerp(_snap_pos, k)
	velocity = velocity.lerp(_snap_vel, k)
	_visual_yaw = lerp_angle(_visual_yaw, _snap_yaw, k)
	if _rig(): _rig().rotation.y = _visual_yaw


@rpc("any_peer", "unreliable_ordered")
func _net_sync(pos: Vector3, vel: Vector3, vis_yaw: float) -> void:
	if not is_inside_tree() or is_multiplayer_authority():
		return
	if NetworkManager and NetworkManager.is_online:
		var sender := multiplayer.get_remote_sender_id()
		if sender != 1 and NetworkManager.get_pid_for_peer(sender) != player_id:
			return
	apply_net_state(pos, vel, vis_yaw)

# ====================================================================
# AEGIS AIR MANEUVERS (P1 / Iron Man) — ported from AEGIS aero.js + stunts.js
# ====================================================================
func _aero_update(delta: float, dest: Vector3, on_floor: bool) -> void:
	var v_key: bool = GameManager.is_bound_pressed("p1_flip")
	var u_key: bool = GameManager.is_bound_pressed("p1_loop")
	var z_key: bool = GameManager.is_bound_pressed("p1_reverse")
	var b_key: bool = GameManager.is_bound_pressed("p1_dash")
	var v_tap: bool = v_key and not _mv_v_prev
	var u_tap: bool = u_key and not _mv_u_prev
	var z_tap: bool = z_key and not _mv_z_prev
	var b_tap: bool = b_key and not _mv_b_prev
	_mv_v_prev = v_key
	_mv_u_prev = u_key
	_mv_z_prev = z_key
	_mv_b_prev = b_key
	_mv_delay = maxf(0.0, _mv_delay - delta)
	if not _flying and _mv_mode != "flip":
		_mv_mode = ""
		_mv_pitch = 0.0
		_mv_roll = 0.0
		_mv_drift = 0.0
	var side_in: int = 0
	if Input.is_action_pressed(_act_left): side_in = -1
	elif Input.is_action_pressed(_act_right): side_in = 1
	var heading: Vector3 = Vector3(-sin(_visual_yaw), 0.0, -cos(_visual_yaw))
	var right_v: Vector3 = Vector3(cos(_visual_yaw), 0.0, -sin(_visual_yaw))
	var speed_xz: float = Vector2(velocity.x, velocity.z).length()
	# ── start a maneuver ──────────────────────────────────────────────
	if _mv_mode == "":
		if v_tap:
			if not _flying:
				_set_flying(true, on_floor)
			if side_in != 0:
				_mv_mode = "cork"
				_mv_side = side_in
				_mv_travel = clampf(speed_xz, FLY_SPEED * 0.6, FLY_BOOST_SPEED)
				_mv_span = 0.984
				_mv_t = 0.0
				_mv_a = 0.0
				_mv_axis = heading
				_mv_right = right_v
			else:
				_mv_mode = "flip"
				_mv_span = 0.81
				_mv_t = 0.0
				if global_position.y < 1.6:
					velocity.y = maxf(velocity.y, 5.0)
		elif _flying and not on_floor and u_tap:
			var rr: float = clampf(speed_xz * 0.371, 2.6, 6.4)
			if global_position.y + rr * 2.0 <= FLY_MAX_ALTITUDE - 0.5:
				_mv_radius = rr
				_mv_mode = "loop"
				_mv_span = 2.44
				_mv_t = 0.0
				_mv_a = 0.0
				_mv_axis = heading
		elif _flying and z_tap and _mv_delay <= 0.0:
			_mv_mode = "reverse"
			_mv_span = 0.73
			_mv_t = 0.0
			_mv_ang = 0.0
			_mv_delay = 0.99
		elif _flying and b_tap and _mv_delay <= 0.0:
			_mv_mode = "dash"
			_mv_span = 0.29
			_mv_t = 0.0
			_mv_dash = heading
			_mv_delay = 1.09
	# ── advance / drive velocity ─────────────────────────────────────
	if _mv_mode != "":
		_mv_t += delta
		var u: float = clampf(_mv_t / _mv_span, 0.0, 1.0)
		var sm: float = u * u * (3.0 - 2.0 * u)
		var dts: float = maxf(delta, 0.0001)
		if _mv_mode == "dash":
			velocity = velocity.lerp(_mv_dash * AERO_DASH_SPEED, 1.0 - exp(-delta * 26.0))
		elif _mv_mode == "flip":
			_mv_pitch = -TAU * sm
			velocity.y += (AERO_FLIP_LIFT * sin(u * TAU) - velocity.y) * (1.0 - exp(-delta * 12.0))
			velocity.x += (dest.x - velocity.x) * delta * 2.0
			velocity.z += (dest.z - velocity.z) * delta * 2.0
		elif _mv_mode == "cork":
			var e0: float = _mv_a * _mv_a * (3.0 - 2.0 * _mv_a)
			var th0: float = TAU * e0
			var th1: float = TAU * sm
			var dx: float = float(_mv_side) * (AERO_CORK_SIDE * (sm - e0) + AERO_CORK_WAVE * (sin(th1) - sin(th0)))
			velocity = _mv_axis * _mv_travel + _mv_right * (dx / dts)
			velocity.y = AERO_CORK_LIFT * (cos(th0) - cos(th1)) / dts
			_mv_roll = -th1 * float(_mv_side)
			_mv_a = u
		elif _mv_mode == "loop":
			var a0: float = _mv_a
			var r_dt: float = _mv_radius / dts
			var la: float = TAU * a0
			var lb: float = TAU * u
			var extra: float = maxf(0.0, delta - (u - a0) * _mv_span)
			velocity = _mv_axis * (r_dt * (sin(lb) - sin(la)) + TAU * r_dt * extra / _mv_span)
			velocity.y = r_dt * (cos(la) - cos(lb))
			_mv_pitch = TAU * u
			_mv_a = u
		elif _mv_mode == "reverse":
			velocity.x *= exp(-delta * 5.2)
			velocity.z *= exp(-delta * 5.2)
			velocity.y = AERO_REV_LIFT * sin(PI * u)
			if u > 0.6:
				velocity.x += (dest.x - velocity.x) * (1.0 - exp(-delta * 5.0))
				velocity.z += (dest.z - velocity.z) * (1.0 - exp(-delta * 5.0))
			_mv_pitch = TAU * sm
			var ang: float = PI * sm
			var da: float = ang - _mv_ang
			_mv_ang = ang
			_visual_yaw += da
			var cam := get_viewport().get_camera_3d()
			if cam and cam.has_method("add_yaw"):
				cam.call("add_yaw", da)
		if u >= 1.0:
			_mv_mode = ""
			_mv_pitch = 0.0
			_mv_roll = 0.0
			_mv_a = 0.0
	# ── drift (hold Alt in flight): air brake / slidey banked turn ────
	var want_drift: bool = _flying and _mv_mode == "" and _mv_delay <= 0.0 \
		and GameManager.is_bound_pressed("p1_drift") and speed_xz > 4.0
	_mv_drift += ((1.0 if want_drift else 0.0) - _mv_drift) * (1.0 - exp(-delta * 11.0))
	if _mv_drift > 0.09 and _mv_mode == "" and not _boosting:
		var k_d: float = exp(-delta * 0.61)
		velocity.x = velocity.x * k_d + dest.x * delta * 0.41
		velocity.z = velocity.z * k_d + dest.z * delta * 0.41


func _get_run_input() -> bool:
	var slot := _key_slot()
	if InputMap.has_action("p%d_run" % slot):
		return Input.is_action_pressed("p%d_run" % slot)
	return GameManager.is_bound_pressed("p1_run") if slot == 1 else GameManager.is_bound_pressed("p2_run")

func _get_crouch_input() -> bool:
	var slot := _key_slot()
	if InputMap.has_action("p%d_crouch" % slot):
		return Input.is_action_pressed("p%d_crouch" % slot)
	# Physical polls: KP 2 sends KEY_DOWN (not KEY_KP_2) while NumLock is off.
	return GameManager.is_bound_pressed("p1_crouch") if slot == 1 else GameManager.is_bound_pressed("p2_crouch")


# ====================================================================
# SIGNALS — COMBAT REACTIONS
# ====================================================================
func _on_health_changed(pid: int, current: float, _maximum: float) -> void:
	if pid == player_id and current < _last_health and not _is_dead:
		_weapon.set("hurt_t", 0.22)
		_anim.call("trigger_hurt")
		var cam := get_viewport().get_camera_3d()
		if cam and ai_controller == null and cam.has_method("shake_hit"): cam.shake_hit()
	if pid == player_id: _last_health = current


func _on_player_died(dead_id: int) -> void:
	if dead_id != player_id or _is_dead: return
	_is_dead = true
	set_physics_process(false)

	var j: Dictionary = _skeleton.get("joints")
	if j.has("torso"):      (j["torso"] as Node3D).rotation      = Vector3(0.1,  0.0,  0.2)
	if j.has("head"):       (j["head"]  as Node3D).rotation      = Vector3(0.3,  0.0,  0.4)
	if j.has("shoulder_l"): (j["shoulder_l"] as Node3D).rotation = Vector3(-0.3, 0.0, -1.0)
	if j.has("shoulder_r"): (j["shoulder_r"] as Node3D).rotation = Vector3(-0.3, 0.0,  1.0)
	if j.has("elbow_l"):    (j["elbow_l"] as Node3D).rotation    = Vector3(-0.6, 0.0,  0.0)
	if j.has("elbow_r"):    (j["elbow_r"] as Node3D).rotation    = Vector3(-0.6, 0.0,  0.0)
	if j.has("hip_l"):      (j["hip_l"]   as Node3D).rotation    = Vector3( 0.4, 0.0,  0.3)
	if j.has("hip_r"):      (j["hip_r"]   as Node3D).rotation    = Vector3(-0.3, 0.0, -0.4)
	if j.has("knee_l"):     (j["knee_l"]  as Node3D).rotation    = Vector3( 1.2, 0.0,  0.0)
	if j.has("knee_r"):     (j["knee_r"]  as Node3D).rotation    = Vector3( 0.8, 0.0,  0.0)

	if _rig():
		var tw := create_tween().set_parallel(true)
		tw.tween_property(_rig(), "rotation:z", PI / 2.0, 0.55).set_ease(Tween.EASE_IN)
		tw.tween_property(_rig(), "position:y", 0.12,     0.55).set_ease(Tween.EASE_IN)


func _on_game_over(winner_id: int) -> void:
	if winner_id == player_id and not _is_dead:
		_has_won = true


# ====================================================================
# INPUT — scroll wheel weapon swap
# ====================================================================
func _unhandled_input(event: InputEvent) -> void:
	_refresh_is_local()
	if not is_local or (NetworkManager and NetworkManager.is_online and not is_multiplayer_authority()): return
	if _is_dead or is_idle_clone: return

	if player_id != 2 or not GameManager or GameManager.is_armed(2): return
	# AI-driven Blue never plants from raw input - its brain does (see _apply_ai_input).
	if ai_controller != null: return

	# P2 (Blue, unarmed while in 3D) plants a clone at the crosshair with KP 1.
	# NOT the mouse: _unhandled_input is broadcast to every node, and P1 fires
	# with LMB in 3D - a mouse handler here planted a clone for Blue every
	# time Iron Man pulled the trigger. Online remote play keeps the mouse.
	var plant_pressed: bool = false
	if event is InputEventKey and event.pressed and not event.echo:
		plant_pressed = GameManager.matches_bound_event("p2_clone", event)
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
		plant_pressed = NetworkManager != null and NetworkManager.is_online
	if not plant_pressed:
		return

	var cam := get_viewport().get_camera_3d()
	if cam == null or _implant_cd > 0.0:
		return
	var sc   := get_viewport().get_visible_rect().size / 2.0
	var from := cam.project_ray_origin(sc)
	var to   := from + cam.project_ray_normal(sc) * 200.0
	var q    := PhysicsRayQueryParameters3D.create(from, to)
	q.collision_mask = 1
	q.exclude = [get_rid()]
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	if not hit.is_empty():
		var hit_pos: Vector3 = hit.get("position")
		_pending_clone_pos = hit_pos
		if NetworkManager and NetworkManager.is_online and not NetworkManager.is_server_authority():
			NetworkManager.send_to_authority("clone_plant", {"pid": player_id, "pos": hit_pos})
		elif not NetworkManager.is_online or NetworkManager.is_server_authority():
			_implant_clone_at(hit_pos)



# ====================================================================
# BODY HOPPING (P2 ability)
# ====================================================================
func _build_selector_ui() -> void:
	_selector_ui = CanvasLayer.new()
	var bg := ColorRect.new()
	bg.color = Color(0, 0, 0, 0.4)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	_selector_ui.add_child(bg)
	var lbl := Label.new()
	lbl.text = "HOLD [KP +] AND PRESS [1-9] TO HOP"
	lbl.set_anchors_preset(Control.PRESET_CENTER)
	lbl.add_theme_font_size_override("font_size", 42)
	_selector_ui.add_child(lbl)
	_selector_ui.visible = false
	add_child(_selector_ui)


## Same placement rules the AI brain uses (AIController._maybe_plant_clone_3d):
## clamp to the arena, stand on the floor, never stack clones within 3 m.
func _implant_clone_at(pos: Vector3) -> void:
	if _implant_cd > 0.0 or active_clones.size() >= 5: return
	var p := Vector3(clampf(pos.x, -11.0, 11.0), 0.9, clampf(pos.z, -11.0, 11.0))
	for c in active_clones:
		if is_instance_valid(c) and (c as Node3D).global_position.distance_to(p) < 3.0:
			return
	_implant_cd = 1.2
	_implant_clone(p)


func _implant_clone(pos: Vector3) -> void:
	if active_clones.size() >= 5: return
	var script := load("res://Scripts/Player3D.gd") as GDScript
	var clone  := CharacterBody3D.new()
	clone.set_script(script)
	clone.set("player_id", 2)
	clone.set("is_hunter", false)
	clone.position = pos
	clone.set("is_idle_clone", true)
	clone.collision_layer = 2
	clone.collision_mask  = 3
	var cs  := CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	cap.radius = 0.25
	cap.height = 1.8
	cs.shape    = cap
	cs.position = Vector3(0, 0.9, 0)
	clone.add_child(cs)
	clone_counter += 1
	clone.set("clone_number", clone_counter)
	# Every decoy gets its own defensive AI brain (reuses AIController's nav/LOS
	# helpers but never plants clones, body-hops or attacks).
	var enemy_3d = null
	for p in get_tree().get_nodes_in_group("p1_body_3d"):
		if is_instance_valid(p):
			enemy_3d = p
			break
	var diff: int = int(GameManager.ai_difficulty) if is_instance_valid(GameManager) else 2
	var main_ai = ai_controller if not is_idle_clone else null
	if main_ai != null and is_instance_valid(main_ai) and main_ai.get("ai_difficulty") != null:
		diff = int(main_ai.get("ai_difficulty"))
	var ctrl_script := load("res://Scripts/CloneAIController.gd") as GDScript
	var clone_ai: Node = null
	if ctrl_script:
		clone_ai = Node.new()
		clone_ai.name = "CloneAI"
		clone_ai.set_script(ctrl_script)
		clone.set("ai_controller", clone_ai)
	get_parent().add_child(clone)
	if clone_ai != null and clone.is_inside_tree():
		clone.add_child(clone_ai)
		clone_ai.call("setup_clone", clone, enemy_3d, diff)
	active_clones.append(clone)
	print("[CLONE] implant num=%d pos=%s ai=%s" % [clone_counter, str(pos), str(ai_controller != null)])


## Called by GlueWall every physics tick an enemy body is touching the gel.
func apply_glue(t: float) -> void:
	glue_t = maxf(glue_t, t)


## Request a Glue Wall. Clients send an aim intent (origin/yaw/pitch/pos + ts)
## to the authority, which validates range/ground/obstruction/cooldown/3-wall cap
## and broadcasts the resulting wall. Hold-preview, grenade arc and cancel stay local.
func plant_glue_wall_at(pos: Vector3, yaw: float = NAN) -> void:
	if _glue_cd > 0.0 or _is_dead or _has_won:
		return
	if NetworkManager and NetworkManager.is_online and not NetworkManager.is_server_authority():
		var cb := _glue_cam_basis()
		var wy: float = yaw if not is_nan(yaw) else float(cb["yaw"])
		if is_nan(yaw):
			var dd: Vector3 = pos - global_position
			dd.y = 0.0
			if dd.length_squared() > 0.01:
				wy = atan2(dd.x, dd.z)
		var pitch: float = float(cb["pitch"])
		if absf(pitch) > 1.4:
			var d2 := Vector2(pos.x - global_position.x, pos.z - global_position.z).length()
			pitch = clampf((d2 - GLUE_MIN_DIST) / (GLUE_MAX_DIST - GLUE_MIN_DIST) * 1.35 - 0.95, -0.95, 0.45)
		NetworkManager.send_to_authority("gloo_req", {
			"pid": player_id, "origin": global_position, "yaw": wy,
			"pitch": clampf(pitch, -0.95, 0.45), "pos": pos,
			"ts": Time.get_ticks_msec(),
		})
		_glue_cd = GLUE_COOLDOWN
		return
	_glue_cd = GLUE_COOLDOWN
	var main: Node = get_parent()
	while main != null:
		if main.has_method("_authority_spawn_gloo"):
			main.call("_authority_spawn_gloo", player_id, pos, yaw if not is_nan(yaw) else float(_glue_cam_basis()["yaw"]), true, NetworkManager != null and NetworkManager.is_online)
			return
		main = main.get_parent()
	# Standalone fallback (no Main in tree): local spawn, 3-wall cap.
	var alive: Array = []
	for g in get_tree().get_nodes_in_group("glue_walls_3d"):
		if is_instance_valid(g) and g.get("_ending") != true:
			alive.append(g)
	alive.sort_custom(func(a, b): return int(a.get("born")) < int(b.get("born")))
	while alive.size() >= GLUE_MAX_WALLS:
		var oldest = alive.pop_front()
		if is_instance_valid(oldest) and oldest.has_method("shatter"):
			oldest.call("shatter")
		elif is_instance_valid(oldest):
			oldest.queue_free()
	var gp := Vector3(clampf(pos.x, -11.0, 11.0), 0.0, clampf(pos.z, -11.0, 11.0))
	var w: Node3D = _GlueScript.new()
	w.name = "GlueWall"
	w.set("wall_id", 0)
	w.set("owner_id", player_id)
	w.set("owner_pid", player_id)
	get_parent().add_child(w)
	w.global_position = gp
	w.rotation.y = yaw if not is_nan(yaw) else 0.0


## Human Blue (F5): Free Fire-style Gloo Wall - the wall pops up GLUE_PLACE_DIST in
## FRONT of Blue, facing the way the camera looks (turn to the threat first; there is
## no crosshair sniping any more).
func _plant_glue_wall_at_cursor() -> void:
	var dir := Vector3.ZERO
	var cam := get_viewport().get_camera_3d()
	if cam != null:
		var cf: Vector3 = -cam.global_transform.basis.z
		dir = Vector3(cf.x, 0.0, cf.z)
	if dir.length_squared() < 0.0001:
		dir = -global_transform.basis.z
		dir.y = 0.0
	if dir.length_squared() < 0.0001:
		dir = Vector3.FORWARD
	dir = dir.normalized()
	var dist: float = GLUE_PLACE_DIST
	# Never punch the wall through solid level geometry: shorten if something is in the way.
	var chest: Vector3 = global_position + Vector3.UP * 1.0
	var q := PhysicsRayQueryParameters3D.create(chest, chest + dir * (GLUE_PLACE_DIST + 0.4), 1, [get_rid()])
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	if not hit.is_empty():
		var hitp: Vector3 = hit.get("position", chest)
		dist = maxf(1.4, Vector2(hitp.x - global_position.x, hitp.z - global_position.z).length() - 0.45)
	plant_glue_wall_at(global_position + dir * dist)


func retire_clone_ai() -> void:
	var cai = get("ai_controller")
	if cai != null and is_instance_valid(cai) and cai.has_method("retire"):
		cai.call("retire")
		if get("ai_controller") == cai:
			set("ai_controller", null)


func _exit_tree() -> void:
	retire_clone_ai()
	_cancel_glue_preview()
	if _glue_preview != null and is_instance_valid(_glue_preview):
		_glue_preview.queue_free()
	_glue_preview = null
	if _glue_grenade != null and is_instance_valid(_glue_grenade):
		_glue_grenade.queue_free()
	_glue_grenade = null
	if _glue_hand_grenade != null and is_instance_valid(_glue_hand_grenade):
		_glue_hand_grenade.queue_free()
	_glue_hand_grenade = null


## Free Fire F5 flow: hold to aim a live ghost wall (pitch sets distance, camera yaw
## sets facing), release to throw a quick grenade that expands at the locked spot.
## F6 toggles Smart Throw (one tap = instant deploy in front, no preview).
func _update_glue_input() -> void:
	_update_glue_portal()
	var f6: bool = GameManager.is_bound_pressed("p2_smart")
	if f6 and not _f6_prev:
		glue_smart_throw = not glue_smart_throw
		_cancel_glue_preview()
		print("[GLUE] smart_throw=%s" % str(glue_smart_throw))
	_f6_prev = f6
	var wa: bool = GameManager.is_bound_pressed("p2_glue")
	if glue_smart_throw:
		_cancel_glue_preview()
		if wa and not _glue_held and not _glue_throwing:
			_plant_glue_wall_at_cursor()
		_glue_held = wa
		return
	if not wa:
		if _glue_previewing:
			_cancel_glue_preview()
			if _glue_cd <= 0.0 and not _glue_throwing:
				_throw_glue_grenade(_glue_target_pos, _glue_target_yaw)
		_glue_held = false
		return
	# Cancel without spending if another Blue ability is pressed while aiming.
	if GameManager.is_bound_pressed("p2_clone") or GameManager.is_bound_pressed("p2_stomp") \
			or GameManager.is_bound_pressed("p2_shrink") or GameManager.is_bound_pressed("p2_giant") \
			or f6 or _glue_cd > 0.0:
		_cancel_glue_preview()
		_glue_held = true
		return
	if not _glue_held and not _glue_throwing and _glue_cd <= 0.0:
		_glue_previewing = true
		_ensure_glue_preview().visible = true
	_glue_held = true
	if _glue_previewing:
		var aim := _glue_aim_target()
		_glue_target_pos = aim["pos"]
		_glue_target_yaw = aim["yaw"]
		var p: Node3D = _ensure_glue_preview()
		p.global_position = _glue_target_pos
		p.rotation.y = _glue_target_yaw
		p.visible = true
		var hg := _ensure_glue_hand_grenade()
		if hg != null:
			hg.visible = true


func _cancel_glue_preview() -> void:
	_glue_previewing = false
	if _glue_preview != null and is_instance_valid(_glue_preview):
		_glue_preview.visible = false
	if _glue_hand_grenade != null and is_instance_valid(_glue_hand_grenade):
		_glue_hand_grenade.visible = false


func _update_glue_portal() -> void:
	if player_id != 2 or is_idle_clone or _is_dead or _has_won or _portal_busy:
		return
	var nearest: Node3D = null
	var best_d := 4.5
	for w in get_tree().get_nodes_in_group("glue_walls"):
		if w is Node3D and is_instance_valid(w) and int(w.get("owner_id")) == player_id and not bool(w.get("_ending")):
			var d := global_position.distance_to(w.global_position)
			if d < best_d:
				best_d = d
				nearest = w
			elif bool(w.get("portal_open")):
				w.call("set_portal_open", false, _cross_arena_portal_used)
			elif w.has_method("set_portal_hint"):
				w.call("set_portal_hint", false)

	var p_down := Input.is_physical_key_pressed(KEY_P)
	var p_just := p_down and not _o_prev
	_o_prev = p_down

	var k1_down := Input.is_physical_key_pressed(KEY_1)
	var k1_just := k1_down and not _k1_prev
	_k1_prev = k1_down

	var k2_down := Input.is_physical_key_pressed(KEY_2)
	var k2_just := k2_down and not _k2_prev
	_k2_prev = k2_down

	if nearest == null:
		return

	var is_open := bool(nearest.get("portal_open"))
	var mode := int(nearest.get("portal_target"))
	if p_just:
		if not is_open:
			mode = 0 if _cross_arena_portal_used else 1
			nearest.call("set_portal_open", true, _cross_arena_portal_used, mode)
		elif mode == 1:
			nearest.call("set_portal_open", true, _cross_arena_portal_used, 0)
		else:
			nearest.call("set_portal_open", false, _cross_arena_portal_used)
		return
	elif not is_open and nearest.has_method("set_portal_hint"):
		nearest.call("set_portal_hint", true)

	if not is_open:
		return

	if k1_just:
		nearest.call("set_portal_open", true, _cross_arena_portal_used, 0)
	elif k2_just and not _cross_arena_portal_used:
		nearest.call("set_portal_open", true, _cross_arena_portal_used, 1)

	# Walk-in auto-enter (no extra click required once portal is open)
	if best_d <= 1.35 and _portal_cd <= 0.0:
		_do_stealth_portal_transition(nearest, int(nearest.get("portal_target")))


func _do_stealth_portal_transition(wall: Node3D, target_mode: int) -> void:
	_portal_busy = true
	_portal_cd = 1.8
	var rig := _rig()
	if rig != null:
		var tw_in := create_tween()
		tw_in.tween_property(rig, "scale", Vector3(0.12, 1.35, 0.12), 0.18).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN)
		await tw_in.finished

	if _is_dead or _has_won:
		_portal_busy = false
		return

	var cur_sky := global_position.z < -22.0
	var dest_sky := cur_sky
	if target_mode == 1 and not _cross_arena_portal_used:
		_cross_arena_portal_used = true
		dest_sky = not cur_sky

	var dest := _pick_safe_portal_spot(dest_sky)
	if is_instance_valid(wall):
		wall.call("set_portal_open", false, _cross_arena_portal_used)

	# Soft landing above the random spot with gentle descent & smooth scale-in (no exit portal)
	global_position = dest + Vector3(0.0, 2.2, 0.0)
	velocity = Vector3(0.0, -2.5, 0.0)
	if rig != null:
		rig.scale = _size_vec() * 0.08
		var tw_out := create_tween()
		tw_out.tween_property(rig, "scale", _size_vec(), 0.45).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
		await tw_out.finished
	_portal_busy = false


func _pick_safe_portal_spot(in_sky: bool) -> Vector3:
	var space := get_world_3d().direct_space_state
	var fallback := Vector3(0.0, 4.9, -68.0) if in_sky else Vector3(8.0, 0.9, -8.0)
	for _i in 24:
		var rx := randf_range(-21.0, 21.0) if in_sky else randf_range(-10.0, 10.0)
		var rz := randf_range(-77.0, -35.0) if in_sky else randf_range(-10.0, 10.0)
		var top_y := 18.0 if in_sky else 12.0
		var floor_y := 4.0 if in_sky else 0.0
		var q := PhysicsRayQueryParameters3D.create(Vector3(rx, top_y, rz), Vector3(rx, floor_y - 1.0, rz))
		q.collision_mask = 1
		var hit := space.intersect_ray(q)
		if hit and absf(hit.position.y - floor_y) < 0.6:
			return Vector3(rx, hit.position.y + 0.15, rz)
	return fallback


func _glue_cam_basis() -> Dictionary:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		var d2 := -global_transform.basis.z
		d2.y = 0.0
		if d2.length_squared() < 0.0001:
			d2 = Vector3.FORWARD
		return {"dir": d2.normalized(), "yaw": atan2(d2.x, d2.z), "pitch": 0.0}
	var cf: Vector3 = -cam.global_transform.basis.z
	var dir := Vector3(cf.x, 0.0, cf.z)
	if dir.length_squared() < 0.0001:
		dir = -global_transform.basis.z
		dir.y = 0.0
	if dir.length_squared() < 0.0001:
		dir = Vector3.FORWARD
	dir = dir.normalized()
	var pv = cam.get("_pitch")
	if pv == null:
		pv = cam.get("pitch")
	var pitch: float = float(pv) if pv != null else 0.0
	return {"dir": dir, "yaw": atan2(dir.x, dir.z), "pitch": pitch}


## Camera pitch drives throw distance (down = close, up = far); raycast down snaps
## the preview to the ground surface so it never floats.
func _glue_aim_target() -> Dictionary:
	var cd := _glue_cam_basis()
	var dir: Vector3 = cd["dir"]
	var yaw: float = float(cd["yaw"])
	var pitch: float = float(cd["pitch"])
	var dist: float = lerpf(GLUE_MIN_DIST, GLUE_MAX_DIST, clampf((pitch + 0.95) / 1.35, 0.0, 1.0))
	var space := get_world_3d().direct_space_state
	var chest: Vector3 = global_position + Vector3.UP * 1.05
	var fwd := PhysicsRayQueryParameters3D.create(chest, chest + dir * (dist + 0.35), 1, [get_rid()])
	var fh := space.intersect_ray(fwd)
	if not fh.is_empty():
		var hp: Vector3 = fh.get("position", chest)
		dist = clampf(Vector2(hp.x - global_position.x, hp.z - global_position.z).length() - 0.45, GLUE_MIN_DIST, GLUE_MAX_DIST)
	var want: Vector3 = global_position + dir * dist
	want.x = clampf(want.x, -11.0, 11.0)
	want.z = clampf(want.z, -11.0, 11.0)
	var down := PhysicsRayQueryParameters3D.create(want + Vector3.UP * 3.0, want + Vector3.DOWN * 5.0, 1, [get_rid()])
	var dh := space.intersect_ray(down)
	want.y = float(dh.get("position", want).y) if not dh.is_empty() else 0.0
	return {"pos": want, "yaw": yaw, "dist": dist}


## Semi-transparent icy hologram of the wall (no collision), built once per Blue.
func _ensure_glue_preview() -> Node3D:
	if _glue_preview != null and is_instance_valid(_glue_preview):
		return _glue_preview
	const W := 3.0
	const H := 2.4
	const T := 0.32
	var p := Node3D.new()
	p.name = "GlooPreview"
	get_parent().add_child(p)
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.20, 0.76, 1.0, 0.30)
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.emission_enabled = true
	mat.emission = Color(0.20, 0.80, 1.0)
	mat.emission_energy_multiplier = 0.65
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	var slab := BoxMesh.new()
	slab.size = Vector3(W, H, T)
	var s := MeshInstance3D.new()
	s.mesh = slab
	s.material_override = mat
	s.position = Vector3(0.0, H * 0.5, 0.0)
	p.add_child(s)
	var emat := StandardMaterial3D.new()
	emat.albedo_color = Color(0.75, 0.98, 1.0, 0.92)
	emat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	emat.emission_enabled = true
	emat.emission = Color(0.45, 0.95, 1.0)
	emat.emission_energy_multiplier = 1.0
	emat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	var bl := BoxMesh.new()
	bl.size = Vector3(0.045, H + 0.04, T + 0.04)
	var bh := BoxMesh.new()
	bh.size = Vector3(W + 0.04, 0.045, T + 0.04)
	for x in [-W * 0.5, W * 0.5]:
		var e := MeshInstance3D.new()
		e.mesh = bl
		e.material_override = emat
		e.position = Vector3(x, H * 0.5, 0.0)
		p.add_child(e)
	for y in [0.02, H + 0.01]:
		var e := MeshInstance3D.new()
		e.mesh = bh
		e.material_override = emat
		e.position = Vector3(0.0, y, 0.0)
		p.add_child(e)
	var gm := BoxMesh.new()
	gm.size = Vector3(W + 0.14, 0.02, T + 0.55)
	var g := MeshInstance3D.new()
	g.mesh = gm
	g.material_override = emat
	g.position = Vector3(0.0, 0.02, 0.0)
	p.add_child(g)
	_glue_preview = p
	return p


## Small glowing ice grenade held in Blue's right hand while the preview is up.
func _ensure_glue_hand_grenade() -> MeshInstance3D:
	if _glue_hand_grenade != null and is_instance_valid(_glue_hand_grenade):
		return _glue_hand_grenade
	if _skeleton == null or not is_instance_valid(_skeleton):
		return null
	var hr = _skeleton.get("hand_r")
	if hr == null or not (hr is Node3D):
		return null
	var m := SphereMesh.new()
	m.radius = 0.085
	m.height = 0.17
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.55, 0.94, 1.0, 0.90)
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.emission_enabled = true
	mat.emission = Color(0.25, 0.85, 1.0)
	mat.emission_energy_multiplier = 1.1
	var mi := MeshInstance3D.new()
	mi.mesh = m
	mi.material_override = mat
	mi.position = Vector3(0.0, -0.10, -0.06)
	(hr as Node3D).add_child(mi)
	_glue_hand_grenade = mi
	return mi


## Throw a small ice grenade along a fast arc; it expands into the wall on landing.
func _throw_glue_grenade(pos: Vector3, yaw: float) -> void:
	if _glue_cd > 0.0 or _is_dead or _has_won or _glue_throwing:
		return
	var host: Node = get_parent()
	if host == null:
		plant_glue_wall_at(pos, yaw)
		return
	var gm := StandardMaterial3D.new()
	gm.albedo_color = Color(0.62, 0.95, 1.0, 0.95)
	gm.emission_enabled = true
	gm.emission = Color(0.30, 0.90, 1.0)
	gm.emission_energy_multiplier = 1.2
	var mesh := SphereMesh.new()
	mesh.radius = 0.12
	mesh.height = 0.24
	var g := MeshInstance3D.new()
	g.mesh = mesh
	g.material_override = gm
	host.add_child(g)
	var p0: Vector3 = global_position + Vector3.UP * 1.35
	var p1: Vector3 = pos + Vector3.UP * 1.15
	g.global_position = p0
	_glue_grenade = g
	_glue_throwing = true
	var tw := create_tween()
	tw.tween_property(g, "global_position", (p0 + p1) * 0.5 + Vector3.UP * 0.55, GLUE_THROW_TIME * 0.5).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tw.tween_property(g, "global_position", p1, GLUE_THROW_TIME * 0.5).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	tw.tween_callback(func():
		_glue_throwing = false
		if is_instance_valid(g):
			g.queue_free()
		if _glue_grenade == g:
			_glue_grenade = null
		if is_instance_valid(self) and not _is_dead and not _has_won:
			plant_glue_wall_at(pos, yaw)
	)


## A weapon hit on an idle clone pops the decoy instead of hurting the real Blue.
func _dispel_clone() -> void:
	if not is_idle_clone or _is_dead:
		return
	retire_clone_ai()
	_is_dead = true
	print("[CLONE] dispel num=%d hp=%.0f" % [clone_number, GameManager.get_health(2)])
	active_clones.erase(self)
	remove_from_group("p%d_body_3d" % player_id)
	set_physics_process(false)
	velocity = Vector3.ZERO
	queue_free()


func _try_body_hop(cnum: int) -> void:
	var target_clone = null
	for c in active_clones:
		if c.get("clone_number") == cnum and is_instance_valid(c):
			target_clone = c
			break
	if not target_clone: return

	var red_player = null
	for p in get_tree().get_nodes_in_group("p1_body_3d"):
		if p != self and p != target_clone:
			red_player = p
			break
	if red_player:
		var q := PhysicsRayQueryParameters3D.create(
			red_player.global_position + Vector3.UP * 1.5,
			self.global_position + Vector3.UP * 0.9)
		q.exclude = [red_player.get_rid(), self.get_rid(), target_clone.get_rid()]
		var hit := get_world_3d().direct_space_state.intersect_ray(q)
		if hit.is_empty(): return

	target_clone.set("is_idle_clone", false)
	for child in target_clone.get_children():
		if child is Label3D: child.queue_free()
	active_clones.erase(target_clone)
	# The hopped-into clone is now real Blue: retire its decoy brain before
	# the real Blue's AI controller (if any) takes over.
	target_clone.call("retire_clone_ai")
	# The hopped-into shell was built as an idle clone (no shield / Ant-Man kits):
	# give it both, and return the abandoned shell to normal size.
	target_clone.call("_ensure_p2_kits")
	if _ant and is_instance_valid(_ant) and _ant.has_method("reset_state"):
		_ant.call("reset_state")

	self.set("is_idle_clone", true)
	print("[CLONE] HOP p%d -> clone %d" % [player_id, cnum])
	_on_player_died(player_id)

	var cam := get_viewport().get_camera_3d()
	if cam and ai_controller == null: cam.set("target", target_clone)

	if ai_controller and is_instance_valid(ai_controller):
		# Move the brain into the new body, or it keeps driving the corpse.
		var ctrl: Node = ai_controller
		target_clone.set("ai_controller", ctrl)
		self.ai_controller = null
		ctrl.call("replace_body_3d", target_clone)

	if _selector_ui: _selector_ui.visible = false
	Engine.time_scale = 1.0

	if GameManager:
		GameManager.player_died.connect(target_clone._on_player_died)
		GameManager.game_over.connect(target_clone._on_game_over)
		GameManager.health_changed.connect(target_clone._on_health_changed)


# ====================================================================
# IRON MAN FLIGHT
# ====================================================================
func _set_flying(on: bool, on_floor: bool = false) -> void:
	if on:
		_flying = true
		_flight_t = 0.0
		if on_floor:
			# AEGIS-style depart(): launch kick off the deck.
			velocity.y = maxf(velocity.y, FLY_LAUNCH_KICK)
			if _rig(): _rig().scale = _size_vec() * Vector3(0.86, 1.2, 0.86)
	else:
		_flying = false
		_boosting = false
		if _suit and is_instance_valid(_suit):
			_suit.call("flash_repulsor")


func is_flying() -> bool:
	return _flying


func aegis_flight_state() -> Dictionary:
	return {
		"flying": _flying,
		"boost": _boosting,
		"speed": Vector2(velocity.x, velocity.z).length(),
		"altitude": global_position.y,
	}
