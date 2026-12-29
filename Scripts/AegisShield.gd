extends Node3D
## AegisShield.gd — AEGIS defensive / shield weapons for the DEFENDING side
## (Player 2, Blue Assassin) while duelling in 3D (State A).
##
## Ported from AEGIS (github.com/Mnilax/aegis):
##   K  (hold) ......... Aegis guard — frontal damage x0.18 ("Citadel" absorb).
##                       Tap just before impact = PERFECT GUARD (parry): the hit
##                       is negated, 0.53 s invulnerability + riposte shockwave.
##   5 ................. Aegis Field — faceted energy barrier (modules22.js
##                       `barrier()` / `shield()` / `intercept()`): absorbs up to
##                       3 attacks in 3.2 s, 9 s recharge. Each absorb refunds 20%.
##   L ................. Evade — sideways dash with invulnerability frames.
##   S + L ............. Back roll with invulnerability frames.
##
## GameManager.apply_damage() routes every 3D hit on P2 through receive_hit()
## (found via the "aegis_shield_3d" group), so P1's shots, melee, bombs, ram,
## slam and fracture all respect the shield.

const FIELD_TIME := 3.2
const FIELD_RECHARGE := 9.0
const FIELD_CHARGES := 3
const GUARD_FACTOR := 0.18
const PARRY_WINDOW := 0.195
const PARRY_ANIM := 0.405
const PARRY_INVULN := 0.53
const PARRY_REACH := 3.2
const PARRY_DAMAGE := 20.0
const DODGE_DUR := 0.46
const BACKROLL_DUR := 0.91
const DODGE_CD := 0.82
const BACKROLL_CD := 1.08
const DODGE_SPEED := 3.0
const DODGE_BURST := 6.6
const BACKROLL_SPEED := 6.5

const CYAN := Color(0.075, 0.74, 1.0)

var field_t: float = 0.0
var field_cd: float = 0.0
var field_charges: int = 0
var guard_held: bool = false
var parry_window: float = 0.0
var parry_anim_t: float = 0.0
var invuln: float = 0.0
var absorbs: int = 0
var parries: int = 0
var manual_controls: bool = false

var _player: CharacterBody3D
var _t: float = 0.0
var _impact_t: float = 1.0
var _impact_axis: Vector3 = Vector3(0.0, 0.0, 1.0)
var _ring_t: float = 9.0
var _ring_radius: float = 2.0
var _ring_mat: StandardMaterial3D
var _ring_mi: MeshInstance3D

var _field_mi: MeshInstance3D
var _field_mat: ShaderMaterial
var _field_light: OmniLight3D
var _guard_root: Node3D
var _guard_disc: MeshInstance3D
var _guard_ring: MeshInstance3D
var _guard_mat: ShaderMaterial

var _dodge_t: float = 0.0
var _dodge_dur: float = DODGE_DUR
var _dodge_dir: Vector3 = Vector3.RIGHT
var _dodge_cd: float = 0.0
var _dodge_kind: String = "dodge"
var _dodge_side: float = 1.0


func init(player: CharacterBody3D) -> void:
	_player = player


func _ready() -> void:
	add_to_group("aegis_shield_3d")
	_build_visuals()


func reset_state() -> void:
	field_t = 0.0
	field_cd = 0.0
	field_charges = 0
	guard_held = false
	parry_window = 0.0
	parry_anim_t = 0.0
	invuln = 0.0
	_dodge_t = 0.0
	_dodge_cd = 0.0
	_ring_t = 9.0
	_hide_all()


func aegis_state() -> Dictionary:
	return {
		"field_t": field_t, "field_cd": field_cd, "charges": field_charges,
		"guard": guard_held, "parry_window": parry_window, "invuln": invuln,
		"dodge_t": _dodge_t, "dodge_cd": _dodge_cd, "absorbs": absorbs, "parries": parries,
	}


# ── Controls ─────────────────────────────────────────────────────────────────
func set_guard(down: bool) -> void:
	if down and not guard_held:
		parry_window = PARRY_WINDOW
	guard_held = down


func try_field() -> bool:
	if field_cd > 0.0:
		_notify("AEGIS FIELD  /  %.1fs" % field_cd)
		return false
	field_t = FIELD_TIME
	field_cd = FIELD_RECHARGE
	field_charges = FIELD_CHARGES
	_impact_t = 1.0
	_ring_t = 0.0
	_ring_radius = 2.4
	_notify("AEGIS FIELD  /  3 CHARGES")
	return true


func try_dodge(back: bool) -> bool:
	if _dodge_cd > 0.0 or _player == null or not is_instance_valid(_player):
		return false
	if back:
		_dodge_kind = "backroll"
		_dodge_dur = BACKROLL_DUR
		_dodge_cd = BACKROLL_CD
		_dodge_dir = -_rig_forward()
	else:
		_dodge_kind = "dodge"
		_dodge_dur = DODGE_DUR
		_dodge_cd = DODGE_CD
		var dodge_pid: int = 2
		var dodge_pid_v = _player.get("_input_pid")
		if dodge_pid_v != null:
			dodge_pid = int(dodge_pid_v)
		var side: float = Input.get_axis("p%d_left" % dodge_pid, "p%d_right" % dodge_pid)
		if absf(side) < 0.1:
			side = -_dodge_side
		_dodge_side = signf(side)
		_dodge_dir = _rig_right() * _dodge_side
	_dodge_dir.y = 0.0
	if _dodge_dir.length_squared() < 0.001:
		_dodge_dir = Vector3.RIGHT
	_dodge_dir = _dodge_dir.normalized()
	_dodge_t = _dodge_dur
	_dodge_side = -_dodge_side
	return true


# ── Tick (called from Player3D._physics_process every physics frame) ─────────
func tick(delta: float) -> void:
	var __pt := Time.get_ticks_usec()
	tick_prof(delta)
	GameManager.prof_add("shield", __pt)


func tick_prof(delta: float) -> void:
	_t += delta
	field_cd = maxf(0.0, field_cd - delta)
	parry_window = maxf(0.0, parry_window - delta)
	parry_anim_t = maxf(0.0, parry_anim_t - delta)
	invuln = maxf(0.0, invuln - delta)
	_dodge_cd = maxf(0.0, _dodge_cd - delta)
	_impact_t += delta
	if _ring_t < 0.5:
		_ring_t += delta
	if _dodge_t > 0.0:
		_dodge_t = maxf(0.0, _dodge_t - delta)
	if field_t > 0.0:
		field_t = maxf(0.0, field_t - delta)
		if field_t <= 0.0:
			field_charges = 0
	# Guard / parry: turn to face the attacker, like AEGIS "Face your attacker".
	if (guard_held or parry_anim_t > 0.0) and parry_anim_t < PARRY_ANIM * 0.5:
		var atk = _attacker_pos()
		if atk != null and _player != null and _player.has_method("_sync_visual_yaw"):
			var atk_pos: Vector3 = atk
			var d: Vector3 = atk_pos - _player.global_position
			d.y = 0.0
			if d.length_squared() > 0.04:
				_player.call("_sync_visual_yaw", atan2(-d.x, -d.z))


func dodge_velocity() -> Vector3:
	if _dodge_t <= 0.0 or _dodge_dur <= 0.0:
		return Vector3.ZERO
	var phase: float = clampf(1.0 - _dodge_t / _dodge_dur, 0.0, 1.0)
	if _dodge_kind == "backroll":
		var drive: float = smoothstep(0.016, 0.187, phase) * (1.0 - smoothstep(0.57, 0.956, phase))
		return _dodge_dir * BACKROLL_SPEED * drive
	return _dodge_dir * (DODGE_SPEED + DODGE_BURST * sin(phase * PI))


func is_dodge_invulnerable() -> bool:
	if _dodge_t <= 0.0 or _dodge_dur <= 0.0:
		return false
	var phase: float = clampf(1.0 - _dodge_t / _dodge_dur, 0.0, 1.0)
	if _dodge_kind == "backroll":
		return phase > 0.071 and phase < 0.718
	return phase < 0.82


# ── Damage interception (called by GameManager.apply_damage) ──────────────────
func receive_hit(amount: float, from_pos: Vector3, _kind: String) -> float:
	if _player == null or not is_instance_valid(_player):
		return amount
	if invuln > 0.0 or is_dodge_invulnerable():
		return 0.0
	# 1) Aegis Field — absorbs the whole attack while charges remain.
	if field_t > 0.0 and field_charges > 0:
		field_charges -= 1
		absorbs += 1
		field_cd = maxf(0.0, field_cd - FIELD_RECHARGE * 0.2)
		_impact_t = 0.0
		var ax: Vector3 = (from_pos - _player.global_position) if from_pos != Vector3.ZERO else _rig_forward()
		ax.y = 0.0
		if ax.length_squared() < 0.001:
			ax = Vector3.FORWARD
		_impact_axis = ax.normalized()
		invuln = 0.17
		if field_charges <= 0:
			field_t = minf(field_t, 0.21)
		_ring_t = 0.0
		_ring_radius = 1.0
		_notify("ABSORBED  /  %d LEFT" % field_charges)
		return 0.0
	# 2) Guard / parry
	if guard_held and _is_front(from_pos):
		if parry_window > 0.0:
			parry_window = 0.0
			parry_anim_t = PARRY_ANIM
			invuln = PARRY_INVULN
			parries += 1
			_parry_riposte()
			_ring_t = 0.0
			_ring_radius = PARRY_REACH
			_notify("PERFECT GUARD")
			return 0.0
		_notify("GUARD")
		return amount * GUARD_FACTOR
	return amount


func _parry_riposte() -> void:
	if _player == null:
		return
	var origin: Vector3 = _player.global_position + Vector3(0.0, 1.0, 0.0)
	for e in get_tree().get_nodes_in_group("p1_body_3d"):
		if not is_instance_valid(e) or e == _player:
			continue
		var n3 := e as Node3D
		if n3 == null:
			continue
		var d: Vector3 = n3.global_position - _player.global_position
		var flat: Vector2 = Vector2(d.x, d.z)
		if flat.length() <= PARRY_REACH:
			if GameManager:
				GameManager.apply_damage(1, PARRY_DAMAGE, _player.global_position, "parry")
			if e is CharacterBody3D:
				var push: Vector3 = _rig_forward() * 7.0
				if flat.length() > 0.05:
					var fn: Vector2 = flat.normalized() * 7.0
					push = Vector3(fn.x, 0.0, fn.y)
				(e as CharacterBody3D).velocity += push + Vector3(0.0, 1.5, 0.0)
			_blood(n3.global_position + Vector3(0.0, 1.1, 0.0), _rig_forward())


func _is_front(from_pos: Vector3) -> bool:
	if from_pos == Vector3.ZERO:
		return true
	var d: Vector3 = from_pos - _player.global_position
	d.y = 0.0
	if d.length_squared() < 0.001:
		return true
	return d.normalized().dot(_rig_forward()) > 0.1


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


func _rig_right() -> Vector3:
	if _player and _player.has_method("_rig"):
		var rig = _player.call("_rig")
		if rig and is_instance_valid(rig):
			var r: Vector3 = (rig as Node3D).global_transform.basis.x
			r.y = 0.0
			if r.length_squared() > 0.001:
				return r.normalized()
	return _rig_forward().cross(Vector3.UP) * -1.0


func _attacker_pos():
	var best = null
	for e in get_tree().get_nodes_in_group("p1_body_3d"):
		if is_instance_valid(e) and e != _player:
			best = (e as Node3D).global_position
			break
	return best


func _notify(text: String) -> void:
	if GameManager:
		GameManager.pop_weapon_name(2, text)


func _blood(pos: Vector3, dir: Vector3) -> void:
	if _player == null or not is_instance_valid(_player):
		return
	var p := CPUParticles3D.new()
	p.emitting = false
	p.one_shot = true
	p.amount = 24
	p.lifetime = 0.45
	p.explosiveness = 0.95
	var mesh := SphereMesh.new()
	mesh.radius = 0.035
	mesh.height = 0.07
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.45, 0.85, 1.0)
	mat.emission_enabled = true
	mat.emission = Color(0.3, 0.8, 1.0)
	mat.emission_energy_multiplier = 3.0
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mesh.material = mat
	p.mesh = mesh
	p.direction = dir
	p.spread = 50.0
	p.initial_velocity_min = 3.0
	p.initial_velocity_max = 9.0
	p.gravity = Vector3(0, -6, 0)
	_player.get_tree().root.add_child(p)
	p.global_position = pos
	p.emitting = true
	_player.get_tree().create_timer(0.9).timeout.connect(p.queue_free)


# ── Visuals ──────────────────────────────────────────────────────────────────
func _build_visuals() -> void:
	# Aegis field: faceted additive shell (AEGIS barrier shader port).
	_field_mi = MeshInstance3D.new()
	var sph := SphereMesh.new()
	sph.radius = 1.0
	sph.height = 2.0
	sph.radial_segments = 20
	sph.rings = 10
	_field_mi.mesh = sph
	_field_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_field_mat = ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled;
uniform vec3 tint = vec3(0.028, 0.55, 1.0);
uniform float life = 0.0;
uniform float elapsed = 0.0;
uniform float impact = 1.0;
uniform vec3 axis = vec3(0.0, 0.0, 1.0);
varying vec3 lpos;
void vertex() {
	lpos = VERTEX;
}
void fragment() {
	float facing = abs(dot(normalize(NORMAL), normalize(VIEW)));
	float rim = pow(clamp(1.0 - facing, 0.0, 1.0), 2.3);
	vec3 n = normalize(lpos);
	vec2 g = UV * vec2(20.0, 10.0);
	vec2 gf = abs(fract(g) - 0.5);
	float seam = 1.0 - smoothstep(0.0, 0.07, min(gf.x, gf.y));
	float scan = exp(-19.0 * abs(n.y - sin(elapsed * 3.0 - 1.57)));
	float pulse = exp(-10.0 * abs(length(n - axis) - impact * 4.0)) * (1.0 - smoothstep(0.24, 0.54, impact));
	vec3 ink = mix(tint, vec3(0.69, 1.0, 1.0), rim * 0.71 + scan * 0.24);
	ink = mix(ink, vec3(1.0, 0.51, 0.12), pulse);
	float a = 0.013 + rim * 0.59 + seam * (0.12 + rim * 0.36) + scan * (0.13 + 0.48 * seam) + pulse * 0.89;
	ALBEDO = ink;
	ALPHA = clamp(life * a, 0.0, 1.0);
}
"""
	_field_mat.shader = sh
	_field_mi.material_override = _field_mat
	_field_mi.visible = false
	add_child(_field_mi)

	_field_light = OmniLight3D.new()
	_field_light.light_color = CYAN
	_field_light.light_energy = 0.0
	_field_light.omni_range = 4.0
	add_child(_field_light)

	# Guard / parry disc in front of the body.
	_guard_root = Node3D.new()
	add_child(_guard_root)
	var gsh := Shader.new()
	gsh.code = """
shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never, shadows_disabled;
uniform vec3 tint : source_color = vec3(0.20, 0.68, 1.0);
uniform float energy = 1.0;
uniform float parry = 0.0;
uniform float elapsed = 0.0;
void fragment() {
	float ndv = clamp(abs(dot(normalize(NORMAL), normalize(VIEW))), 0.0, 1.0);
	float rim = pow(1.0 - ndv, 2.0);
	float lines = 0.5 + 0.5 * sin(UV.y * 46.0 - elapsed * 5.0);
	float cells = smoothstep(0.55, 1.0, abs(sin(UV.x * 3.14159 * 6.0) * sin(UV.y * 3.14159 * 6.0)));
	float pulse = 0.88 + 0.12 * sin(elapsed * 9.0);
	float a = rim * (1.15 + 0.55 * parry) + 0.075 + 0.11 * lines + 0.24 * cells + 0.30 * parry;
	ALBEDO = tint * energy * a * pulse;
	ALPHA = clamp(a * energy, 0.0, 1.0);
}
"""
	_guard_mat = ShaderMaterial.new()
	_guard_mat.shader = gsh
	_guard_mat.set_shader_parameter("tint", Color(0.24, 0.74, 1.0))
	_guard_mat.set_shader_parameter("energy", 1.15)
	_guard_mat.set_shader_parameter("parry", 0.0)
	_guard_mat.set_shader_parameter("elapsed", 0.0)
	_guard_disc = MeshInstance3D.new()
	var ds := SphereMesh.new()
	ds.radius = 1.0
	ds.height = 2.0
	ds.radial_segments = 32
	ds.rings = 16
	_guard_disc.mesh = ds
	_guard_disc.material_override = _guard_mat
	_guard_disc.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_guard_disc.scale = Vector3(0.62, 0.92, 0.07)
	_guard_root.add_child(_guard_disc)
	_guard_ring = MeshInstance3D.new()
	var tor := TorusMesh.new()
	tor.inner_radius = 0.60
	tor.outer_radius = 0.66
	tor.rings = 32
	tor.ring_segments = 8
	_guard_ring.mesh = tor
	var rm := StandardMaterial3D.new()
	rm.albedo_color = Color(0.55, 0.92, 1.0, 0.85)
	rm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	rm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	rm.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	rm.emission_enabled = false
	_guard_ring.material_override = rm
	_guard_ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_guard_root.add_child(_guard_ring)
	_guard_ring.visible = false
	_guard_root.visible = false

	# Shockwave ring (parry / field absorb).
	_ring_mi = MeshInstance3D.new()
	var tor2 := TorusMesh.new()
	tor2.inner_radius = 0.86
	tor2.outer_radius = 1.0
	tor2.rings = 40
	tor2.ring_segments = 8
	_ring_mi.mesh = tor2
	_ring_mat = StandardMaterial3D.new()
	_ring_mat.albedo_color = Color(0.6, 0.95, 1.0, 0.9)
	_ring_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_ring_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_ring_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	_ring_mat.emission_enabled = true
	_ring_mat.emission = Color(0.5, 0.9, 1.0)
	_ring_mat.emission_energy_multiplier = 4.0
	_ring_mi.material_override = _ring_mat
	_ring_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_ring_mi.visible = false
	add_child(_ring_mi)


func _hide_all() -> void:
	if _field_mi: _field_mi.visible = false
	if _field_light: _field_light.light_energy = 0.0
	if _guard_root: _guard_root.visible = false
	if _ring_mi: _ring_mi.visible = false


func _process(delta: float) -> void:
	if _player == null or not is_instance_valid(_player):
		return
	var is_3d: bool = GameManager == null or GameManager.is_3d_mode
	var origin: Vector3 = _player.global_position

	# ── Aegis field shell ────────────────────────────────────────────────────
	var on: bool = field_t > 0.0 and is_3d
	_field_mi.visible = on
	if on:
		var age: float = FIELD_TIME - field_t
		_field_mat.set_shader_parameter("elapsed", age)
		_field_mat.set_shader_parameter("impact", clampf(_impact_t, 0.0, 1.0))
		_field_mat.set_shader_parameter("axis", _impact_axis)
		_field_mat.set_shader_parameter("life",
			smoothstep(0.0, 0.13, age) * smoothstep(0.0, 0.32, field_t))
		var s: float = 1.08 * (0.64 + 0.36 * smoothstep(0.0, 0.19, age)) + 0.02 * sin(age * 7.0)
		_field_mi.global_position = origin + Vector3(0.0, 1.02, 0.0)
		_field_mi.scale = Vector3(s, s, s)
		_field_light.global_position = origin + Vector3(0.0, 1.2, 0.0)
		_field_light.light_energy = 1.6 + 0.5 * sin(_t * 9.0) + 3.0 * maxf(0.0, 1.0 - _impact_t * 3.0)

	# ── Guard / parry disc ───────────────────────────────────────────────────
	var guarding: bool = (guard_held or parry_anim_t > 0.0) and is_3d
	_guard_root.visible = guarding
	if guarding:
		var fwd: Vector3 = _rig_forward()
		var parrying: bool = parry_anim_t > 0.0
		var burst: float = 1.0
		if parrying:
			burst = 1.0 + 0.55 * (parry_anim_t / PARRY_ANIM)
		var gpos: Vector3 = origin + Vector3(0.0, 1.05, 0.0) + fwd * (0.78 + (0.25 if parrying else 0.0))
		_guard_root.global_transform = Transform3D(Basis.looking_at(fwd, Vector3.UP), gpos)
		_guard_disc.scale = Vector3(0.60 * burst, 0.90 * burst, 0.07)
		_guard_ring.rotation.z += delta * (6.0 if parrying else 1.6)
		_guard_mat.set_shader_parameter("elapsed", _t)
		_guard_mat.set_shader_parameter("parry", 1.0 if parrying else 0.0)
		_guard_mat.set_shader_parameter("energy", 1.45 if parrying else 1.15)
		_guard_ring.scale = Vector3.ONE * (0.98 * burst)

	# ── Shockwave ring ───────────────────────────────────────────────────────
	if _ring_t < 0.4:
		_ring_mi.visible = is_3d
		var k: float = clampf(_ring_t / 0.4, 0.0, 1.0)
		var rr: float = lerpf(0.35, _ring_radius, 1.0 - pow(1.0 - k, 3.0))
		_ring_mi.global_position = origin + Vector3(0.0, 1.0, 0.0)
		_ring_mi.scale = Vector3(rr, 1.0, rr)
		_ring_mat.albedo_color = Color(0.6, 0.95, 1.0, 0.9 * (1.0 - k))
		_ring_mat.emission_energy_multiplier = 4.0 * (1.0 - k) + 0.2
	else:
		_ring_mi.visible = false
