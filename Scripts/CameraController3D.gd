extends Camera3D
## CameraController3D.gd — AEGIS over-the-shoulder chase camera (ported from AEGIS by Mnilax).
##
## Replicates AEGIS's in-game camera rig:
##   • Mouse look drives yaw/pitch directly (rad/px sensitivity, ±160 px per-event clamp,
##     ±1.43 rad pitch range); sensitivity tightens while aiming (RMB).
##   • Camera sits behind the player's chest (eye_height 1.34) at cam_dist 4.4 m with a
##     0.79 m over-the-shoulder lateral offset and a 0.48 m vertical lift.
##   • FOV 61° base, damped at 6/s: +10° when boosting, −14° when aiming, + up to 3°
##     with speed. camDist/offset damp with the same feel (boost pulls in + centres the
##     view, aim pulls in + shifts shoulder, idle hover moves the rig in low & close).
##   • Wall sweep from the chest pivot to the desired rig position (min 0.18 m, 0.08 m
##     back-off), ground clamp 0.21 m above the floor, player rig hidden under 0.78 m.
##   • Turn/slip roll and recoil/impact shake feed camera rotation (YXZ euler), like AEGIS.
##
## Keeps the CharOfLead contract: `target`, set_targets(), cycle_target(), shake_fire(),
## shake_hit().

@export var target: Node3D

@export_group("AEGIS Look")
@export var mouse_sensitivity: float = 0.00206      # rad per pixel (AEGIS hip-fire look)
@export var aim_sensitivity: float = 0.00132        # rad per pixel while aiming (RMB)
@export var aim_sens_lerp: float = 12.0
@export var mouse_clamp: float = 160.0              # px clamp per mouse event
@export var pitch_limit: float = 1.43               # ±rad (AEGIS: ±82°)
@export var start_pitch: float = -0.066
@export var invert_y: bool = false
@export var turn_roll: float = 0.009                # roll per horizontal mouse px
@export var turn_roll_limit: float = 0.7

@export_group("AEGIS Rig")
@export var base_fov: float = 61.0
@export var base_dist: float = 4.4
@export var shoulder_offset: float = 0.79
@export var eye_height: float = 1.34
@export var rig_lift: float = 0.48
@export var move_damp: float = 6.0                  # AEGIS damp rate for fov / camDist / offset
@export var aim_dist_pull: float = 1.45
@export var aim_shoulder_push: float = 0.13
@export var aim_fov_pull: float = 14.0
@export var boost_fov_push: float = 10.0
@export var boost_dist_pull: float = 0.45
@export var boost_offset_pull: float = 0.74
@export var boost_lift_push: float = 0.16
@export var speed_fov_push: float = 3.0
@export var speed_dist_push: float = 0.95
@export var hover_dist_pull: float = 0.97
@export var hover_offset_push: float = 0.168
@export var hover_drop: float = 0.393
@export var min_wall_dist: float = 0.18
@export var wall_backoff: float = 0.08
@export var ground_clearance: float = 0.21
@export var hide_distance: float = 0.78

@export_group("Shake")
@export var shake_decay: float = 10.0

var _yaw: float = 0.0
var _pitch: float = -0.066
var _cam_dist: float = 4.4
var _offset: float = 0.79
var _hover_view: float = 0.0
var _aim: float = 0.0
var _turn: float = 0.0
var _roll: float = 0.0
var _recoil: float = 0.0
var _fov_cur: float = 61.0
var _shake: float = 0.0
var _shake_t: float = 0.0
var _first_frame: bool = true
var _ai_target: bool = false   # target is driven by AIController (no human mouse)
var _auto_follow: bool = false # target is human P2 (numpad): chase its facing while it walks
var manual_yaw_serial: int = 0 # bumped whenever a human steers the view (mouse / arrows)
var _steer_hold: float = 0.0   # > 0 after a human mouse/arrow steer: auto-follow yields to it
## OFF: Blue's camera behaves exactly like Red's — moving never turns the view, only the
## mouse / arrow keys do.  ON: the view swings in behind Blue's back while he walks.
var p2_chase_camera: bool = false

# Target switching (V key / set_targets from Main)
var _all_targets: Array[Node3D] = []
var _target_index: int = 0


func _ready() -> void:
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	near = 0.05
	far = 2500.0
	_sync_from_settings()
	if GameManager and not GameManager.controls_changed.is_connected(_sync_from_settings):
		GameManager.controls_changed.connect(_sync_from_settings)
	_fov_cur = base_fov
	fov = base_fov
	_cam_dist = base_dist
	_offset = shoulder_offset
	_pitch = start_pitch
	if is_instance_valid(target):
		_yaw = float(target.get("_visual_yaw")) if target.get("_visual_yaw") != null else 0.0
	rotation_order = EULER_ORDER_YXZ


func _sync_from_settings() -> void:
	if GameManager == null:
		return
	base_fov = GameManager.cam_base_fov
	base_dist = GameManager.cam_base_dist
	shoulder_offset = GameManager.cam_shoulder_offset
	rig_lift = GameManager.cam_rig_lift
	p2_chase_camera = GameManager.cam_p2_chase
	invert_y = GameManager.invert_y


# ── Public API kept from the old controller ──────────────────────────────────
func shake_fire() -> void:
	if GameManager and not GameManager.cam_shake_enabled:
		return
	_shake = maxf(_shake, 0.06)


func shake_hit() -> void:
	if GameManager and not GameManager.cam_shake_enabled:
		return
	_shake = maxf(_shake, 0.18)


## Weapon recoil (radians): a short upward kick that decays back to the player's
## own aim, so the reticle jumps and recovers instead of permanently drifting.
## (WeaponFactory used to add degrees straight into the old orbit camera's _pitch.)
func recoil_up(amount_rad: float) -> void:
	_recoil = clampf(_recoil + amount_rad, -pitch_limit, 0.45)


## Put the rig back behind the target's facing (rematch / hard reset).
func reset_view() -> void:
	_recoil = 0.0
	_aim = 0.0
	_turn = 0.0
	_roll = 0.0
	_shake = 0.0
	_hover_view = 0.0
	_pitch = start_pitch
	if is_instance_valid(target):
		var vy = target.get("_visual_yaw")
		_yaw = float(vy) if vy != null else target.rotation.y
	_first_frame = true


func cycle_target() -> void:
	if _all_targets.size() < 2:
		print("[Camera] cycle_target: only %d targets registered, cannot switch." % _all_targets.size())
		return
	_show_rig_of(target)
	_target_index = (_target_index + 1) % _all_targets.size()
	target = _all_targets[_target_index]
	_recoil = 0.0
	print("[Camera] Switched to target index %d: %s" % [_target_index, target.name])
	_first_frame = true
	_auto_follow = false
	_steer_hold = 0.0
	if target:
		var vy2 = target.get("_visual_yaw")
		_yaw = float(vy2) if vy2 != null else target.rotation.y
		_hover_view = 0.0


func set_targets(targets: Array) -> void:
	for t in _all_targets:
		_show_rig_of(t)
	_all_targets.clear()
	for t in targets:
		if t is Node3D:
			_all_targets.append(t)
	_target_index = 0
	_recoil = 0.0
	if _all_targets.size() > 0:
		target = _all_targets[0]
		_first_frame = true


func add_yaw(d: float) -> void:
	# AEGIS reversal: swing the chase camera around with the suit's 180° turn.
	_yaw = wrapf(_yaw + d, -PI, PI)
	_first_frame = false


func get_yaw() -> float:
	return _yaw


## True while the rig is auto-chasing a human P2 (Blue) target's facing.
func is_auto_following() -> bool:
	return _auto_follow


func snap_to_target() -> void:
	_first_frame = true


# ── Input: AEGIS look ────────────────────────────────────────────────────────
func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		# CoL-only camera-target cycle (default F1, remappable in Controls Menu).
		if GameManager and GameManager.matches_bound_event("cam_target", event):
			cycle_target()
		return

	# AEGIS requestLock(): any click while the cursor is free grabs it again for look.
	if event is InputEventMouseButton and event.pressed \
			and Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
		return

	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED and is_instance_valid(target) and not _ai_target:
		var mx: float = clampf(event.relative.x, -mouse_clamp, mouse_clamp)
		var my: float = clampf(event.relative.y, -mouse_clamp, mouse_clamp)
		if GameManager and GameManager.invert_y:
			my = -my
		elif invert_y:
			my = -my
		var base_sens: float = GameManager.mouse_sensitivity if GameManager else mouse_sensitivity
		var k: float = lerpf(base_sens, aim_sensitivity * (base_sens / 0.00206), _aim)
		_yaw -= mx * k
		_turn = clampf(_turn - mx * turn_roll, -turn_roll_limit, turn_roll_limit)
		_pitch = clampf(_pitch - my * k, -pitch_limit, pitch_limit)
		_first_frame = false
		manual_yaw_serial += 1
		_steer_hold = 1.5


# ── Per-tick AEGIS camera frame ──────────────────────────────────────────────
func _physics_process(delta: float) -> void:
	var __pt := Time.get_ticks_usec()
	_physics_process_prof(delta)
	GameManager.prof_add("cam3d", __pt)


func _physics_process_prof(delta: float) -> void:
	if not is_instance_valid(target):
		return
	# AI-driven target (spectated, or the AI's side of "vs AI"): no human mouse
	# steers this rig, so the camera chases the fighter's own facing and tilts
	# down as it climbs — instead of keeping a fixed heading the fighter runs and
	# flies out of, which is what made the view look wrong.
	var ai_c = target.get("ai_controller")
	_ai_target = ai_c != null and is_instance_valid(ai_c)
	if _ai_target:
		var vy = target.get("_visual_yaw")
		if vy != null:
			var want_yaw: float = float(vy)
			var d_yaw: float = wrapf(want_yaw - _yaw, -PI, PI)
			if absf(d_yaw) > 2.6:
				# The fighter spun round (orbit → dive / melee flip): cut straight to
				# the new heading instead of swinging the view through the wrong side.
				_yaw = want_yaw
			else:
				_yaw = lerp_angle(_yaw, want_yaw, 1.0 - exp(-7.5 * delta))
		var alt: float = maxf(0.0, target.global_position.y - 0.9)
		_pitch = _damp(_pitch, start_pitch - clampf(alt * 0.1, 0.0, 0.52), 2.5, delta)
		_turn = _damp(_turn, 0.0, 10.0, delta)
	var body: CharacterBody3D = target as CharacterBody3D
	var speed: float = body.velocity.length() if body else _node_speed(target)
	# Human P2 (Blue, numpad) target: no mouse steers this rig while Blue walks, so
	# chase Blue's own facing as soon as he moves — the view swings in behind his
	# walk direction instead of leaving him walking out of frame.
	_steer_hold = maxf(_steer_hold - delta, 0.0)
	_auto_follow = false
	if not _ai_target:
		var tpid = target.get("player_id")
		_auto_follow = p2_chase_camera and tpid != null and int(tpid) == 2 and speed > 0.8 and _steer_hold <= 0.0
	if _auto_follow:
		var vyh = target.get("_visual_yaw")
		if vyh != null:
			var want_h: float = float(vyh)
			var d_h: float = wrapf(want_h - _yaw, -PI, PI)
			if absf(d_h) > 2.6:
				_yaw = want_h
			else:
				_yaw = lerp_angle(_yaw, want_h, 1.0 - exp(-6.0 * delta))
		_turn = _damp(_turn, 0.0, 10.0, delta)
	# AEGIS arrow-key steer + aim (AEGIS: WASD move, arrows steer / aim).
	if not _ai_target:
		# Physical arrow keys ONLY. A numpad key pressed with NumLock OFF reports the
		# arrow *keycode* (KP 2 -> KEY_DOWN, KP 4/6/8 -> LEFT/RIGHT/UP), so the ui_*
		# actions used to tilt/steer the camera while the player was only using Blue's
		# numpad controls. Physical codes ignore the numpad entirely.
		var kx: float = clampf(_bound_axis("cam_left", "cam_right") + _joy_axis(JOY_AXIS_LEFT_X, 0.35), -1.0, 1.0)
		var ky: float = clampf(_bound_axis("cam_up", "cam_down") + _joy_axis(JOY_AXIS_LEFT_Y, 0.35), -1.0, 1.0)
		if absf(kx) > 0.01 and not _auto_follow:
			_yaw -= kx * 2.4 * delta
			_turn = clampf(_turn - kx * turn_roll * 30.0 * delta, -turn_roll_limit, turn_roll_limit)
			_first_frame = false
			manual_yaw_serial += 1
			_steer_hold = 1.5
		if absf(ky) > 0.01:
			_pitch = clampf(_pitch - ky * 1.6 * delta, -pitch_limit, pitch_limit)
			_first_frame = false
			_steer_hold = 1.5

	var flying: bool = false
	var boosting: bool = false
	if target.has_method("aegis_flight_state"):
		var st: Dictionary = target.call("aegis_flight_state")
		flying = bool(st.get("flying", false))
		boosting = bool(st.get("boost", false))

	# Aim (RMB) — AEGIS `aim`
	var aim_want: float = 1.0 if ((GameManager.is_bound_pressed("p1_beam") if GameManager else Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT)) and not _ai_target) else 0.0
	_aim = lerpf(_aim, aim_want, clampf(aim_sens_lerp * delta, 0.0, 1.0))

	# Recoil kick decays back into the player's aim (AEGIS damp rate).
	_recoil = _damp(_recoil, 0.0, 9.0, delta)
	var look_pitch: float = clampf(_pitch + _recoil, -pitch_limit, pitch_limit)

	var boost: float = 1.0 if boosting else 0.0
	var chase: float = boost * (1.0 - _aim)

	# Idle-hover view: when hovering still in flight, pull the rig in low & close.
	var idle_air: float = 1.0 if (flying and _aim < 0.5) else 0.0
	var focus: float = idle_air * (1.0 - smoothstep(speed, 2.0, 19.0))
	_hover_view = _damp(_hover_view, focus, 3.7 if focus > _hover_view else 8.0, delta)

	# Lateral slip (m/s along camera-right) drives offset drift + roll.
	var lateral: Vector3 = Vector3(cos(_yaw), 0.0, -sin(_yaw))
	var lat_speed: float = 0.0
	if body:
		lat_speed = body.velocity.dot(lateral)
	var slip: float = clampf(lat_speed / 9.0, -1.0, 1.0)

	# FOV — AEGIS: 61 base, +boost*10, -aim*14, +min(3, speed*.066)
	var desired_fov: float = base_fov + boost * boost_fov_push - _aim * aim_fov_pull \
		+ minf(speed_fov_push, speed * 0.066)
	_fov_cur = _damp(_fov_cur, desired_fov, move_damp, delta)
	fov = _fov_cur

	# camDist — AEGIS: 4.4 + hover/glide/chase/boost/aim terms + speed trim
	var desired_dist: float = base_dist - hover_dist_pull * _hover_view - 0.873 * chase \
		- boost_dist_pull * boost - aim_dist_pull * _aim + minf(speed_dist_push, speed * 0.022)
	_cam_dist = _damp(_cam_dist, desired_dist, move_damp, delta)

	# Shoulder offset — AEGIS: .79 + hover*.168 - slip*.24*(1-aim) + aim*.13 - boost*.74
	var desired_offset: float = shoulder_offset + hover_offset_push * _hover_view \
		- 0.24 * slip * (1.0 - _aim) + aim_shoulder_push * _aim - boost_offset_pull * boost
	_offset = _damp(_offset, desired_offset, move_damp, delta)

	# Rig vectors (AEGIS heading/lateral/vertical)
	var cp: float = cos(look_pitch)
	var heading: Vector3 = Vector3(-sin(_yaw) * cp, sin(look_pitch), -cos(_yaw) * cp)
	var vertical: Vector3 = lateral.cross(heading)

	# Ant-Man: the pivot follows the target's current body height, so shrinking
	# (0.24x) or growing (2.7x) keeps the shoulder view locked to the body.
	var eh: float = eye_height
	if target.has_method("body_eye_height"):
		eh = maxf(0.25, float(target.call("body_eye_height")))
	var base: Vector3 = target.global_position + Vector3.UP * eh
	base.y -= hover_drop * _hover_view + 0.223 * chase

	var delta_v: Vector3 = heading * (-_cam_dist) + lateral * _offset \
		+ vertical * (rig_lift + boost * boost_lift_push)

	var len_v: float = delta_v.length()
	var dirn: Vector3 = delta_v / len_v if len_v > 0.0001 else Vector3.BACK
	var cam_pos: Vector3 = base

	# Wall sweep from the chest pivot toward the desired rig position.
	var space: PhysicsDirectSpaceState3D = get_world_3d().direct_space_state
	var obstacles: Array[RID] = []
	if body:
		obstacles.append(body.get_rid())
	var d: float = len_v
	if space:
		var q := PhysicsRayQueryParameters3D.create(base, base + dirn * len_v, 1, obstacles)
		q.hit_from_inside = false
		var hit: Dictionary = space.intersect_ray(q)
		if not hit.is_empty():
			var hp: Vector3 = hit["position"]
			d = maxf(min_wall_dist, (hp - base).length() - wall_backoff)
	cam_pos = base + dirn * d

	# Ground clamp (AEGIS: camera.y = max(camera.y, ground + 0.21))
	if space:
		var gq := PhysicsRayQueryParameters3D.create(
			Vector3(cam_pos.x, base.y + 0.4, cam_pos.z),
			Vector3(cam_pos.x, base.y - 9.0, cam_pos.z), 1, obstacles)
		gq.hit_from_inside = false
		var gh: Dictionary = space.intersect_ray(gq)
		if not gh.is_empty():
			var gp: Vector3 = gh["position"]
			cam_pos.y = maxf(cam_pos.y, gp.y + ground_clearance)

	# Hide the player rig when the camera is squeezed inside it.
	var rig: Node3D = _rig_of(target)
	if rig:
		rig.visible = d > hide_distance

	# Shake + roll (AEGIS YXZ euler)
	_shake_t += delta
	_shake = _damp(_shake, 0.0, shake_decay, delta)
	_turn = _damp(_turn, 0.0, 4.0, delta)
	var roll_target: float = _turn * (0.13 * (1.0 - _aim)) - 0.26 * slip * (1.0 - _aim) + 0.062 * sin(_shake_t * 1.9)
	_roll = lerp_angle(_roll, roll_target, 1.0 - exp(-8.0 * delta))

	global_position = cam_pos
	rotation = Vector3(
		look_pitch + _shake * sin(_shake_t * 83.0) * 0.047,
		_yaw,
		_roll + _shake * cos(_shake_t * 95.0) * 0.045
	)
	_first_frame = false


func _damp(a: float, b: float, lambda: float, delta: float) -> float:
	# AEGIS's exponential damp(): frame-rate independent, never overshoots.
	return lerp(a, b, 1.0 - exp(-lambda * delta))


func _bound_axis(neg_id: String, pos_id: String) -> float:
	if GameManager == null:
		return 0.0
	return (1.0 if GameManager.is_bound_pressed(pos_id) else 0.0) - (1.0 if GameManager.is_bound_pressed(neg_id) else 0.0)


func _phys_axis(neg: Key, pos: Key) -> float:
	# Arrow keys by PHYSICAL position: numpad 2/4/6/8 (NumLock off) report arrow
	# keycodes but keep their KP physical codes, so they never steer the camera.
	return (1.0 if Input.is_physical_key_pressed(pos) else 0.0) - (1.0 if Input.is_physical_key_pressed(neg) else 0.0)


func _joy_axis(axis: JoyAxis, dead: float) -> float:
	var v: float = Input.get_joy_axis(0, axis)
	return 0.0 if absf(v) < dead else signf(v)


func _node_speed(n: Node3D) -> float:
	if n is RigidBody3D:
		return (n as RigidBody3D).linear_velocity.length()
	return 0.0


func _show_rig_of(t: Node3D) -> void:
	if not is_instance_valid(t):
		return
	var r: Node3D = _rig_of(t)
	if r:
		r.visible = true


func _rig_of(t: Node3D) -> Node3D:
	var sk = t.get("_skeleton")
	if sk != null and is_instance_valid(sk):
		var r = sk.get("rig")
		if r is Node3D:
			return r as Node3D
	return null
