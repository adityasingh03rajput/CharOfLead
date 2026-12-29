extends Node3D
## AntManPowers.gd — ANT-MAN (Pym Particle) powers for the unarmed 3D side
## (Player 2, Blue Iron Man) while duelling in 3D (State A).
##
##   R .......... SHRINK toggle (0.24x): tiny + fast, takes 42% damage, light punch
##   T .......... GIANT toggle (2.7x): huge + armoured (62% damage), slow, heavy hits
##   F / Enter / .  EMBIGGENED PUNCH: size-scaled melee cone (6 / 12 / 32 dmg + knockback)
##   G .......... PYM STOMP: radial shockwave (1.5 m 8 / 2.6 m 15 / 4.8 m 34 dmg + launch)
##
## While either size is active the body origin stays on the floor (the rig scales
## from the feet), the CharacterBody3D capsule is resized to the new height so P1's
## hitscan shots and melee reach actually have to track the tiny/gigantic body, and
## GameManager.apply_damage() multiplies incoming 3D damage through incoming_mult().
##
## AI: AIController drives `command(cmd)` through the virtual "ant" channel
## ("shrink" / "giant" / "normal" / "punch" / "stomp") — same as the human keys.

const SIZE_TINY := 0.24
const SIZE_NORMAL := 1.0
const SIZE_GIANT := 2.7
const BASE_RADIUS := 0.25
const BASE_HEIGHT := 1.8
const PUNCH_CD := 0.55
const STOMP_CD := 4.5

# Per-size combat numbers, keyed by size name.
const PUNCH_DMG  := {"tiny": 6.0,  "normal": 12.0, "giant": 32.0}
const PUNCH_REACH := {"tiny": 1.7, "normal": 2.3,  "giant": 4.6}
const PUNCH_PUSH := {"tiny": 3.0,  "normal": 6.0,  "giant": 14.0}
const STOMP_RADIUS := {"tiny": 1.5, "normal": 2.6, "giant": 4.8}
const STOMP_DMG  := {"tiny": 8.0,  "normal": 15.0, "giant": 34.0}
const STOMP_PUSH := {"tiny": 4.0,  "normal": 8.0,  "giant": 16.0}
const IN_DMG_MULT := {"tiny": 0.42, "normal": 1.0, "giant": 0.62}
const MOVE_MULT   := {"tiny": 1.5,  "normal": 1.0,  "giant": 0.66}
const JUMP_MULT   := {"tiny": 0.85, "normal": 1.0,  "giant": 1.05}
const LABEL := {"tiny": "ANT-MAN SHRINK  /  0.24x", "normal": "ANT-MAN NORMAL SIZE",
	"giant": "ANT-MAN GIANT  /  2.70x"}

const CYAN := Color(0.42, 0.84, 1.0)
const PYMT_ORANGE := Color(1.0, 0.45, 0.14)

var size_name: String = "normal"
var size_cur: float = SIZE_NORMAL
var manual_controls: bool = false
var punches: int = 0
var stomps: int = 0
var hits_dealt: float = 0.0

var _player: CharacterBody3D
var _cs: CollisionShape3D
var _cap: CapsuleShape3D
var _punch_cd: float = 0.0
var _stomp_cd: float = 0.0
var _t: float = 0.0

# Pym particle burst ring + light
var _ring_mi: MeshInstance3D
var _ring_mat: StandardMaterial3D
var _light: OmniLight3D
var _fx_t: float = 9.0
var _fx_radius: float = 2.0
var _fx_col: Color = CYAN


func init(player: CharacterBody3D) -> void:
	_player = player


func _ready() -> void:
	add_to_group("antman_powers_3d")
	_build_visuals()
	_find_shape()
	_apply_size(SIZE_NORMAL)


func reset_state() -> void:
	size_name = "normal"
	size_cur = SIZE_NORMAL
	_punch_cd = 0.0
	_stomp_cd = 0.0
	_fx_t = 9.0
	_apply_size(SIZE_NORMAL)
	if _ring_mi: _ring_mi.visible = false
	if _light: _light.light_energy = 0.0


func ant_state() -> Dictionary:
	var r: float = 0.0
	var h: float = 0.0
	if _cap:
		r = _cap.radius
		h = _cap.height
	return {
		"size": size_name, "scale": size_cur, "punch_cd": _punch_cd, "stomp_cd": _stomp_cd,
		"punches": punches, "stomps": stomps, "radius": r, "height": h,
		"hits": hits_dealt, "in_mult": incoming_mult(),
	}


# ── Size accessors (read by Player3D / CameraController3D / GameManager) ──────
func visual_scale() -> float:
	return size_cur


func incoming_mult(_kind: String = "") -> float:
	return float(IN_DMG_MULT.get(size_name, 1.0))


func move_mult() -> float:
	return float(MOVE_MULT.get(size_name, 1.0))


func jump_mult() -> float:
	return float(JUMP_MULT.get(size_name, 1.0))


func on_floor() -> bool:
	return _player != null and is_instance_valid(_player) and _player.is_on_floor()


func size_is(n: String) -> bool:
	return size_name == n


# ── Controls ─────────────────────────────────────────────────────────────────
func toggle_shrink() -> bool:
	if size_name == "tiny":
		_set_size("normal")
	else:
		_set_size("tiny")
	return true


func toggle_giant() -> bool:
	if size_name == "giant":
		_set_size("normal")
	else:
		_set_size("giant")
	return true


func command(cmd: String) -> bool:
	match cmd:
		"shrink", "tiny":
			if size_name != "tiny":
				_set_size("tiny")
			return true
		"giant":
			if size_name != "giant":
				_set_size("giant")
			return true
		"normal":
			if size_name != "normal":
				_set_size("normal")
			return true
		"punch":
			return try_punch(false)
		"punch_upper":
			return try_punch(true)
		"stomp":
			return try_stomp()
	return false


func _set_size(n: String) -> void:
	size_name = n
	var col: Color = PYMT_ORANGE if n == "giant" else CYAN
	_fx_burst(col, 2.2 if n == "giant" else 1.4)
	_suit_flash()
	var msg: String = String(LABEL.get(n, ""))
	if msg != "":
		_notify(msg)


func try_punch(upper: bool = false) -> bool:
	if _player == null or not is_instance_valid(_player):
		return false
	if _punch_cd > 0.0:
		_notify("EMBIGGEN PUNCH  /  %.2fs" % _punch_cd)
		return false
	_punch_cd = PUNCH_CD
	punches += 1
	var dmg: float = float(PUNCH_DMG.get(size_name, 12.0))
	var reach: float = float(PUNCH_REACH.get(size_name, 2.3))
	var push: float = float(PUNCH_PUSH.get(size_name, 6.0))
	var up: float = 3.0 if not upper else 5.5
	if size_name == "giant":
		up += 4.0
	var fwd: Vector3 = _rig_forward()
	var origin: Vector3 = _player.global_position
	var chest_y: float = 1.15 * size_cur
	var landed: bool = false
	var best_pos: Vector3 = Vector3.ZERO
	for e in get_tree().get_nodes_in_group("p1_body_3d"):
		if not is_instance_valid(e) or e == _player:
			continue
		var n3 := e as Node3D
		if n3 == null:
			continue
		var d: Vector3 = n3.global_position - origin
		var dy: float = d.y
		d.y = 0.0
		var dist: float = d.length()
		if dist > reach:
			continue
		# Vertical reach: a giant swats a low flyer, a tiny Blue only reaches ankles.
		if absf(dy) > BASE_HEIGHT * size_cur + 1.2:
			continue
		var dir: Vector3 = d / dist if dist > 0.001 else fwd
		if dist > reach * 0.5 and dir.dot(fwd) < 0.1:
			continue
		if GameManager:
			GameManager.apply_damage(1, dmg, origin, "ant_punch")
		hits_dealt += dmg
		landed = true
		best_pos = n3.global_position + Vector3(0.0, 1.0, 0.0)
		if e is CharacterBody3D:
			(e as CharacterBody3D).velocity += dir * push + Vector3(0.0, up, 0.0)
		break
	_suit_flash()
	var fx_pos: Vector3 = origin + Vector3(0.0, chest_y, 0.0) + fwd * minf(reach, 2.2)
	_fx_burst(PYMT_ORANGE if size_name == "giant" else Color(0.7, 0.9, 1.0), 1.0 if size_name == "tiny" else (1.8 if size_name == "normal" else 3.2), fx_pos)
	_shake(landed, 1.6 if size_name == "giant" else 0.6)
	if landed:
		_ring_burst(origin + Vector3(0.0, 0.9 * size_cur, 0.0), PYMT_ORANGE if size_name == "giant" else CYAN,
			minf(reach, 3.6) * 0.75)
	match size_name:
		"giant": _notify("GIANT PUNCH  /  %.0f DMG" % dmg)
		"tiny": _notify("ANT STING  /  %.0f DMG" % dmg)
		_: _notify("EMBIGGEN PUNCH  /  %.0f DMG" % dmg)
	return true


func try_stomp() -> bool:
	if _player == null or not is_instance_valid(_player):
		return false
	if not on_floor():
		_notify("PYM STOMP  /  LAND FIRST")
		return false
	if _stomp_cd > 0.0:
		_notify("PYM STOMP  /  %.1fs" % _stomp_cd)
		return false
	_stomp_cd = STOMP_CD
	stomps += 1
	var radius: float = float(STOMP_RADIUS.get(size_name, 2.6))
	var dmg: float = float(STOMP_DMG.get(size_name, 15.0))
	var push: float = float(STOMP_PUSH.get(size_name, 8.0))
	var up: float = 2.5 if size_name == "tiny" else (5.0 if size_name == "normal" else 8.0)
	var origin: Vector3 = _player.global_position
	var landed: bool = false
	for e in get_tree().get_nodes_in_group("p1_body_3d"):
		if not is_instance_valid(e) or e == _player:
			continue
		var n3 := e as Node3D
		if n3 == null:
			continue
		var d: Vector3 = n3.global_position - origin
		var dy: float = d.y
		d.y = 0.0
		if d.length() > radius or absf(dy) > 5.0:
			continue
		var dir: Vector3 = d.normalized() if d.length() > 0.001 else Vector3.FORWARD
		if GameManager:
			GameManager.apply_damage(1, dmg, origin, "ant_stomp")
		hits_dealt += dmg
		landed = true
		if e is CharacterBody3D:
			(e as CharacterBody3D).velocity += dir * push + Vector3(0.0, up, 0.0)
	_suit_flash()
	_ring_burst(origin + Vector3(0.0, 0.25, 0.0), PYMT_ORANGE if size_name == "giant" else CYAN, radius, 0.55)
	_fx_burst(PYMT_ORANGE if size_name == "giant" else CYAN, radius * 0.6, origin + Vector3(0.0, 0.6, 0.0))
	_shake(landed, 2.2 if size_name == "giant" else 1.0)
	match size_name:
		"giant": _notify("GIANT STOMP  /  %.0f DMG" % dmg)
		"tiny": _notify("ANT TREMOR  /  %.0f DMG" % dmg)
		_: _notify("PYM STOMP  /  %.0f DMG" % dmg)
	return true


# ── Tick (called from Player3D._physics_process every physics frame) ─────────
func tick(delta: float) -> void:
	var __pt := Time.get_ticks_usec()
	tick_prof(delta)
	GameManager.prof_add("ant", __pt)


func tick_prof(delta: float) -> void:
	_t += delta
	_punch_cd = maxf(0.0, _punch_cd - delta)
	_stomp_cd = maxf(0.0, _stomp_cd - delta)
	var target: float = SIZE_NORMAL
	match size_name:
		"tiny": target = SIZE_TINY
		"giant": target = SIZE_GIANT
	if absf(size_cur - target) > 0.0005:
		size_cur = lerpf(size_cur, target, 1.0 - exp(-14.0 * delta))
		if absf(size_cur - target) < 0.006:
			size_cur = target
		_apply_size(size_cur)


func _apply_size(s: float) -> void:
	if _cs == null or not is_instance_valid(_cs):
		_find_shape()
	if _cs == null or not is_instance_valid(_cs) or _cap == null:
		return
	var r: float = clampf(BASE_RADIUS * s, 0.06, 1.1)
	var h: float = maxf(BASE_HEIGHT * s, r * 2.06)
	if absf(_cap.radius - r) > 0.0005:
		_cap.radius = r
	if absf(_cap.height - h) > 0.0005:
		_cap.height = h
	var want_y: float = h * 0.5
	if absf(_cs.position.y - want_y) > 0.0005:
		_cs.position = Vector3(0.0, want_y, 0.0)


func _find_shape() -> void:
	if _player == null or not is_instance_valid(_player):
		return
	for c in _player.get_children():
		if c is CollisionShape3D and (c as CollisionShape3D).shape is CapsuleShape3D:
			_cs = c as CollisionShape3D
			_cap = _cs.shape as CapsuleShape3D
			return


# ── Helpers ──────────────────────────────────────────────────────────────────
func _rig_forward() -> Vector3:
	if _player and _player.has_method("_rig"):
		var rig = _player.call("_rig")
		if rig and is_instance_valid(rig):
			var f: Vector3 = -(rig as Node3D).global_transform.basis.z
			f.y = 0.0
			if f.length_squared() > 0.001:
				return f.normalized()
	var f2: Vector3 = -_player.global_transform.basis.z if _player else Vector3.FORWARD
	f2.y = 0.0
	return f2.normalized() if f2.length_squared() > 0.001 else Vector3.FORWARD


func _notify(text: String) -> void:
	if GameManager:
		GameManager.pop_weapon_name(2, text)


func _suit_flash() -> void:
	if _player == null:
		return
	var s = _player.get("_suit")
	if s and is_instance_valid(s) and s.has_method("flash_repulsor"):
		s.call("flash_repulsor")


func _shake(landed: bool, amount: float) -> void:
	if not landed:
		return
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam and cam.has_method("shake_hit"):
		# Never shake the gunner's own aim on a miss: the victim (P1) is the human
		# who owns this camera in the 3D duel, so only shake when the camera rig
		# is not following this player.
		if cam.get("target") != _player:
			cam.call("shake_hit")


# ── Visuals ──────────────────────────────────────────────────────────────────
func _build_visuals() -> void:
	# Pym particle ring: one torus, retinted per burst.
	_ring_mi = MeshInstance3D.new()
	var tor := TorusMesh.new()
	tor.inner_radius = 0.86
	tor.outer_radius = 1.0
	tor.rings = 40
	tor.ring_segments = 8
	_ring_mi.mesh = tor
	_ring_mat = StandardMaterial3D.new()
	_ring_mat.albedo_color = Color(0.5, 0.9, 1.0, 0.9)
	_ring_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_ring_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_ring_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	_ring_mat.emission_enabled = true
	_ring_mat.emission = Color(0.5, 0.9, 1.0)
	_ring_mat.emission_energy_multiplier = 4.0
	_ring_mi.material_override = _ring_mat
	_ring_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_ring_mi.visible = false
	_ring_mi.top_level = true
	add_child(_ring_mi)

	_light = OmniLight3D.new()
	_light.light_color = CYAN
	_light.light_energy = 0.0
	_light.omni_range = 5.0
	_light.top_level = true
	add_child(_light)


func _fx_burst(col: Color, _radius: float, at: Vector3 = Vector3.INF) -> void:
	_fx_col = col
	_fx_t = 0.0
	_fx_radius = maxf(0.7, _radius)
	if _light:
		var p: Vector3 = at if at != Vector3.INF else (_player.global_position + Vector3(0.0, 1.2, 0.0) if _player else Vector3.ZERO)
		_light.global_position = p
		_light.light_color = col
		_light.light_energy = 4.5
		_light.omni_range = maxf(4.0, _radius * 3.0)
	if _ring_mi:
		_ring_mi.global_position = at if at != Vector3.INF else (_player.global_position + Vector3(0.0, 0.9, 0.0) if _player else Vector3.ZERO)


var _ring2_t: float = 9.0
var _ring2_radius: float = 2.0
var _ring2_dur: float = 0.4
var _ring2_col: Color = CYAN
var _ring2_mi: MeshInstance3D
var _ring2_mat: StandardMaterial3D


func _ring_burst(at: Vector3, col: Color, radius: float, dur: float = 0.4) -> void:
	if _ring2_mi == null:
		_ring2_mi = MeshInstance3D.new()
		var tor := TorusMesh.new()
		tor.inner_radius = 0.9
		tor.outer_radius = 1.0
		tor.rings = 48
		tor.ring_segments = 6
		_ring2_mi.mesh = tor
		_ring2_mat = StandardMaterial3D.new()
		_ring2_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_ring2_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_ring2_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		_ring2_mat.emission_enabled = true
		_ring2_mi.material_override = _ring2_mat
		_ring2_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_ring2_mi.top_level = true
		add_child(_ring2_mi)
	_ring2_col = col
	_ring2_radius = maxf(0.4, radius)
	_ring2_dur = dur
	_ring2_t = 0.0
	_ring2_mi.global_position = at
	_ring2_mi.visible = true


func _process(delta: float) -> void:
	var is_3d: bool = GameManager == null or GameManager.is_3d_mode
	# Pym flash light decay
	if _light:
		_light.light_energy = maxf(0.0, _light.light_energy - delta * 14.0)
		if not is_3d:
			_light.light_energy = 0.0
	# Flash ring
	if _fx_t < 0.35:
		_fx_t += delta
		if _ring_mi:
			_ring_mi.visible = is_3d
			var k: float = clampf(_fx_t / 0.35, 0.0, 1.0)
			var rr: float = lerpf(0.3, _fx_radius, 1.0 - pow(1.0 - k, 3.0))
			_ring_mi.scale = Vector3(rr, 0.5, rr)
			_ring_mat.albedo_color = Color(_fx_col.r, _fx_col.g, _fx_col.b, 0.85 * (1.0 - k))
			_ring_mat.emission = _fx_col
			_ring_mat.emission_energy_multiplier = 4.0 * (1.0 - k) + 0.2
	elif _ring_mi and _ring_mi.visible:
		_ring_mi.visible = false
	# Shockwave ring (punch / stomp)
	if _ring2_t < _ring2_dur:
		_ring2_t += delta
		if _ring2_mi:
			_ring2_mi.visible = is_3d
			var k2: float = clampf(_ring2_t / _ring2_dur, 0.0, 1.0)
			var rr2: float = lerpf(0.35, _ring2_radius, 1.0 - pow(1.0 - k2, 3.0))
			_ring2_mi.scale = Vector3(rr2, 1.0, rr2)
			_ring2_mat.albedo_color = Color(_ring2_col.r, _ring2_col.g, _ring2_col.b, 0.9 * (1.0 - k2))
			_ring2_mat.emission = _ring2_col
			_ring2_mat.emission_energy_multiplier = 4.0 * (1.0 - k2) + 0.3
	elif _ring2_mi and _ring2_mi.visible:
		_ring2_mi.visible = false
