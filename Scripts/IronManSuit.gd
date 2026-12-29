extends Node3D
## IronManSuit.gd — procedural Iron Man armour built on the SkeletonBuilder rig.
##
## Builds its meshes onto the exact same joint hierarchy the procedural humanoid
## uses (pelvis, spine, torso, neck, head, shoulder/elbow/hand, hip/knee/foot),
## so WalkCycle, AnimationLayers, SpineController, HeadController, FootIK and
## SecondaryMotion drive the suit automatically.
##
## Adds: hot-rod-red / gold metallic plating, glowing arc reactor (+ light),
## glowing eyes, repulsor palms that flash when firing, and boot/back thruster
## flames that respond to Player3D's flight state via set_thrust()/flash_repulsor().

const RED := Color(0.60, 0.03, 0.035)
const GOLD := Color(0.89, 0.65, 0.19)
const DARK := Color(0.055, 0.06, 0.075)
const CYAN := Color(0.50, 0.93, 1.0)
const FLAME := Color(1.0, 0.56, 0.17)

## Palette 0 = hot-rod red / gold (Player 1), 1 = blue / steel "Blue Iron Man" (Player 2).
const BLUE_ARMOR := Color(0.075, 0.27, 0.93)
const STEEL := Color(0.78, 0.85, 0.93)
const BLUE_FLAME := Color(0.42, 0.80, 1.0)

var palette: int = 0
var thrust: float = 0.0
var boost: float = 0.0

var mat_red: StandardMaterial3D
var mat_gold: StandardMaterial3D
var mat_dark: StandardMaterial3D
var mat_glow: StandardMaterial3D
var mat_flame: StandardMaterial3D

var _flames: Array[MeshInstance3D] = []
var _palm_l_mat: StandardMaterial3D
var _palm_r_mat: StandardMaterial3D
var _reactor_mat: StandardMaterial3D
var _reactor_light: OmniLight3D
var _repulsor_flash: float = 0.0
var _t: float = 0.0


func build(skel: Node3D, data: Resource, weapon_factory: Node) -> void:
	var pal = data.get("suit_palette") if data != null else null
	palette = int(pal) if pal != null else 0
	_make_materials()
	var rig: Node3D = skel.get("rig") as Node3D
	if rig == null:
		return

	# ── Pelvis ────────────────────────────────────────────────────────────────
	var pelvis: Node3D = skel.call("_joint", "pelvis", rig, Vector3(0, 0.95, 0))
	_sphere(pelvis, 0.5, Vector3(0, -0.02, 0), mat_red, Vector3(0.36, 0.22, 0.27))
	_box(pelvis, Vector3(0.375, 0.055, 0.265), Vector3(0, 0.058, 0), mat_gold)
	_box(pelvis, Vector3(0.115, 0.11, 0.04), Vector3(0, -0.035, -0.118), mat_gold)
	_box(pelvis, Vector3(0.06, 0.15, 0.17), Vector3(0.187, -0.02, 0), mat_red)
	_box(pelvis, Vector3(0.06, 0.15, 0.17), Vector3(-0.187, -0.02, 0), mat_red)
	_sphere(pelvis, 0.045, Vector3(0.182, 0.045, 0), mat_gold)
	_sphere(pelvis, 0.045, Vector3(-0.182, 0.045, 0), mat_gold)

	# ── Abdomen / flex section ────────────────────────────────────────────────
	var spine: Node3D = skel.call("_joint", "spine", pelvis, Vector3(0, 0.08, 0))
	_sphere(spine, 0.5, Vector3(0, 0.12, 0.005), mat_dark, Vector3(0.30, 0.26, 0.22))
	_box(spine, Vector3(0.255, 0.042, 0.195), Vector3(0, 0.025, -0.004), mat_red)
	_box(spine, Vector3(0.24, 0.042, 0.18), Vector3(0, 0.085, -0.004), mat_gold)
	_box(spine, Vector3(0.225, 0.042, 0.17), Vector3(0, 0.145, -0.004), mat_red)

	# ── Torso ─────────────────────────────────────────────────────────────────
	var torso: Node3D = skel.call("_joint", "torso", spine, Vector3(0, 0.22, 0))
	_sphere(torso, 0.5, Vector3(0, 0.125, 0), mat_red, Vector3(0.46, 0.39, 0.31))
	_sphere(torso, 0.5, Vector3(0, 0.275, 0.015), mat_red, Vector3(0.50, 0.19, 0.26))
	# gold chest plate (two halves meeting at the reactor)
	_sphere(torso, 0.5, Vector3(0.108, 0.195, -0.095), mat_gold, Vector3(0.195, 0.16, 0.11))
	_sphere(torso, 0.5, Vector3(-0.108, 0.195, -0.095), mat_gold, Vector3(0.195, 0.16, 0.11))
	# red upper-pec overlays
	_sphere(torso, 0.5, Vector3(0.112, 0.25, -0.085), mat_red, Vector3(0.165, 0.10, 0.095))
	_sphere(torso, 0.5, Vector3(-0.112, 0.25, -0.085), mat_red, Vector3(0.165, 0.10, 0.095))
	# collar ring
	_cyl(torso, 0.115, 0.135, 0.06, Vector3(0, 0.31, 0.005), mat_gold)
	# side heat vents
	_box(torso, Vector3(0.035, 0.11, 0.13), Vector3(0.225, 0.135, 0.015), mat_gold)
	_box(torso, Vector3(0.035, 0.11, 0.13), Vector3(-0.225, 0.135, 0.015), mat_gold)
	# arc reactor (housing + glowing core + light)
	_cyl(torso, 0.066, 0.072, 0.045, Vector3(0, 0.178, -0.148), mat_dark, Vector3(90, 0, 0))
	_reactor_mat = mat_glow.duplicate()
	_cyl(torso, 0.045, 0.045, 0.05, Vector3(0, 0.178, -0.16), _reactor_mat, Vector3(90, 0, 0))
	_sphere(torso, 0.03, Vector3(0, 0.178, -0.172), mat_glow)
	_reactor_light = OmniLight3D.new()
	_reactor_light.light_color = CYAN
	_reactor_light.light_energy = 0.55
	_reactor_light.omni_range = 1.8
	_reactor_light.omni_attenuation = 1.6
	_reactor_light.position = Vector3(0, 0.178, -0.32)
	torso.add_child(_reactor_light)
	# back thruster pack
	for sx in [-1.0, 1.0]:
		_cyl(torso, 0.058, 0.068, 0.25, Vector3(0.108 * sx, 0.185, 0.165), mat_red)
		_cyl(torso, 0.064, 0.064, 0.035, Vector3(0.108 * sx, 0.09, 0.165), mat_gold)
		_cyl(torso, 0.052, 0.038, 0.075, Vector3(0.108 * sx, 0.032, 0.165), mat_gold)
		_flame(torso, Vector3(0.108 * sx, -0.005, 0.165), 0.05, 0.36)
	_box(torso, Vector3(0.10, 0.09, 0.05), Vector3(0, 0.20, 0.185), mat_gold)

	# ── Neck + helmet ─────────────────────────────────────────────────────────
	var neck: Node3D = skel.call("_joint", "neck", torso, Vector3(0, 0.32, 0))
	_cyl(neck, 0.068, 0.078, 0.14, Vector3(0, 0.05, 0), mat_dark)

	var head: Node3D = skel.call("_joint", "head", neck, Vector3(0, 0.12, 0))
	_sphere(head, 0.5, Vector3(0, 0.148, 0.005), mat_red, Vector3(0.29, 0.315, 0.30))
	# gold faceplate + jaw
	_sphere(head, 0.5, Vector3(0, 0.128, -0.058), mat_gold, Vector3(0.205, 0.215, 0.165))
	_box(head, Vector3(0.18, 0.13, 0.06), Vector3(0, 0.13, -0.098), mat_gold)
	_sphere(head, 0.5, Vector3(0, 0.052, -0.052), mat_gold, Vector3(0.155, 0.10, 0.165))
	# red cheek plates
	_box(head, Vector3(0.04, 0.135, 0.10), Vector3(0.099, 0.125, -0.058), mat_red)
	_box(head, Vector3(0.04, 0.135, 0.10), Vector3(-0.099, 0.125, -0.058), mat_red)
	# brow ridge
	_sphere(head, 0.5, Vector3(0, 0.218, -0.05), mat_red, Vector3(0.275, 0.09, 0.225))
	# glowing eye slits
	_box(head, Vector3(0.058, 0.018, 0.022), Vector3(0.046, 0.176, -0.132), mat_glow, Vector3(0, 0, -9))
	_box(head, Vector3(0.058, 0.018, 0.022), Vector3(-0.046, 0.176, -0.132), mat_glow, Vector3(0, 0, 9))
	# mouth slit
	_box(head, Vector3(0.07, 0.012, 0.016), Vector3(0, 0.074, -0.128), mat_dark)
	# ear discs
	_cyl(head, 0.038, 0.038, 0.026, Vector3(0.14, 0.148, 0.005), mat_gold, Vector3(0, 0, 90))
	_cyl(head, 0.038, 0.038, 0.026, Vector3(-0.14, 0.148, 0.005), mat_gold, Vector3(0, 0, 90))

	# ── Arms ──────────────────────────────────────────────────────────────────
	var hand_r: Node3D = null
	for sx in [-1.0, 1.0]:
		var side: String = "l" if sx < 0.0 else "r"
		var sh: Node3D = skel.call("_joint", "shoulder_" + side, torso, Vector3(0.28 * sx, 0.26, 0))
		_sphere(sh, 0.5, Vector3(0.01 * sx, 0.02, 0), mat_red, Vector3(0.205, 0.195, 0.245))
		_sphere(sh, 0.5, Vector3(0.03 * sx, -0.025, 0), mat_gold, Vector3(0.165, 0.14, 0.20))
		_cyl(sh, 0.058, 0.052, 0.28, Vector3(0, -0.15, 0), mat_red)
		_cyl(sh, 0.063, 0.063, 0.035, Vector3(0, -0.05, 0), mat_gold)

		var el: Node3D = skel.call("_joint", "elbow_" + side, sh, Vector3(0, -0.3, 0))
		_sphere(el, 0.052, Vector3.ZERO, mat_dark)
		_cyl(el, 0.062, 0.052, 0.26, Vector3(0, -0.14, 0), mat_red)
		_box(el, Vector3(0.115, 0.115, 0.125), Vector3(0, -0.175, 0), mat_gold)
		_box(el, Vector3(0.022, 0.2, 0.08), Vector3(0.058 * sx, -0.13, 0), mat_gold)

		var hand: Node3D = skel.call("_joint", "hand_" + side, el, Vector3(0, -0.28, 0))
		_box(hand, Vector3(0.072, 0.105, 0.095), Vector3(0, -0.05, 0), mat_dark)
		_box(hand, Vector3(0.078, 0.065, 0.038), Vector3(0, -0.045, 0.045), mat_red)
		_box(hand, Vector3(0.078, 0.04, 0.06), Vector3(0, -0.095, 0.02), mat_gold)
		var palm_mat: StandardMaterial3D = mat_glow.duplicate()
		_sphere(hand, 0.032, Vector3(0, -0.105, -0.018), palm_mat)
		if sx > 0.0:
			hand_r = hand
			_palm_r_mat = palm_mat
		else:
			_palm_l_mat = palm_mat

	# ── Legs ──────────────────────────────────────────────────────────────────
	for sx in [-1.0, 1.0]:
		var side: String = "l" if sx < 0.0 else "r"
		var hip: Node3D = skel.call("_joint", "hip_" + side, pelvis, Vector3(0.13 * sx, -0.08, 0))
		_sphere(hip, 0.088, Vector3.ZERO, mat_red)
		_cyl(hip, 0.093, 0.072, 0.42, Vector3(0, -0.22, 0), mat_red)
		_box(hip, Vector3(0.024, 0.30, 0.09), Vector3(0.087 * sx, -0.2, 0), mat_gold)
		_box(hip, Vector3(0.10, 0.085, 0.115), Vector3(0, -0.025, -0.03), mat_gold)

		var knee: Node3D = skel.call("_joint", "knee_" + side, hip, Vector3(0, -0.44, 0))
		_sphere(knee, 0.062, Vector3.ZERO, mat_dark)
		_sphere(knee, 0.5, Vector3(0, 0.005, -0.045), mat_gold, Vector3(0.108, 0.125, 0.08))
		_cyl(knee, 0.071, 0.055, 0.36, Vector3(0, -0.19, 0), mat_red)
		_box(knee, Vector3(0.096, 0.27, 0.042), Vector3(0, -0.185, -0.052), mat_gold)

		var foot: Node3D = skel.call("_joint", "foot_" + side, knee, Vector3(0, -0.38, 0))
		_sphere(foot, 0.055, Vector3.ZERO, mat_gold)
		_box(foot, Vector3(0.135, 0.10, 0.29), Vector3(0, -0.048, -0.075), mat_red)
		_box(foot, Vector3(0.13, 0.075, 0.085), Vector3(0, -0.055, -0.205), mat_gold)
		_box(foot, Vector3(0.142, 0.03, 0.30), Vector3(0, -0.095, -0.075), mat_dark)
		_flame(foot, Vector3(0, -0.105, -0.04), 0.046, 0.32)

	if skel.get("hand_r") == null:
		skel.set("hand_r", hand_r)

	if data.get("is_hunter") and weapon_factory and weapon_factory.has_method("build"):
		weapon_factory.call("build", hand_r, mat_dark)


# ── Runtime: thrusters, reactor pulse, repulsor flash ────────────────────────
func set_thrust(flying: bool, boosting: bool, _speed: float = 0.0) -> void:
	thrust = 1.0 if flying else 0.0
	boost = 1.0 if (flying and boosting) else 0.0


func flash_repulsor() -> void:
	_repulsor_flash = 1.0


func _process(delta: float) -> void:
	var __pt := Time.get_ticks_usec()
	_process_prof(delta)
	GameManager.prof_add("suit", __pt)


func _process_prof(delta: float) -> void:
	_t += delta
	_repulsor_flash = maxf(0.0, _repulsor_flash - delta * 5.5)
	var on: bool = thrust > 0.02
	for i in _flames.size():
		var f: MeshInstance3D = _flames[i]
		f.visible = on
		if on:
			var flick: float = 0.80 + 0.20 * sin(_t * 47.0 + i * 1.7) * sin(_t * 31.0 + i * 0.9)
			var len_s: float = (0.62 + 0.55 * thrust + 0.8 * boost) * flick
			var wid_s: float = 0.82 + 0.3 * thrust + 0.4 * boost
			f.scale = Vector3(wid_s, maxf(0.15, len_s), wid_s)
	if _reactor_light:
		_reactor_light.light_energy = 0.5 + 0.08 * sin(_t * 7.0) + 0.35 * boost
	if _reactor_mat:
		_reactor_mat.emission_energy_multiplier = 3.6 + 0.5 * sin(_t * 5.0) + 2.4 * boost
	var pe: float = 3.4 + 14.0 * _repulsor_flash
	if _palm_l_mat:
		_palm_l_mat.emission_energy_multiplier = pe
	if _palm_r_mat:
		_palm_r_mat.emission_energy_multiplier = pe


# ── Materials ────────────────────────────────────────────────────────────────
func _make_materials() -> void:
	var armor_col: Color = BLUE_ARMOR if palette == 1 else RED
	var trim_col: Color = STEEL if palette == 1 else GOLD
	var flame_col: Color = BLUE_FLAME if palette == 1 else FLAME

	mat_red = StandardMaterial3D.new()
	mat_red.albedo_color = armor_col
	mat_red.metallic = 0.90
	mat_red.roughness = 0.23
	mat_red.rim_enabled = true
	mat_red.rim = 0.45
	mat_red.rim_tint = 0.35

	mat_gold = StandardMaterial3D.new()
	mat_gold.albedo_color = trim_col
	mat_gold.metallic = 0.96
	mat_gold.roughness = 0.18
	mat_gold.rim_enabled = true
	mat_gold.rim = 0.35
	mat_gold.rim_tint = 0.3

	mat_dark = StandardMaterial3D.new()
	mat_dark.albedo_color = DARK
	mat_dark.metallic = 0.70
	mat_dark.roughness = 0.36

	mat_glow = StandardMaterial3D.new()
	mat_glow.albedo_color = CYAN
	mat_glow.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat_glow.emission_enabled = true
	mat_glow.emission = CYAN
	mat_glow.emission_energy_multiplier = 3.6

	mat_flame = StandardMaterial3D.new()
	mat_flame.albedo_color = Color(flame_col.r, flame_col.g, flame_col.b, 0.6)
	mat_flame.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat_flame.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	mat_flame.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat_flame.emission_enabled = true
	mat_flame.emission = flame_col.darkened(0.12)
	mat_flame.emission_energy_multiplier = 1.35


# ── Mesh helpers ─────────────────────────────────────────────────────────────
func _add(parent: Node3D, mesh: Mesh, pos: Vector3, mat: Material, rot_deg: Vector3, scl: Vector3) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.position = pos
	mi.rotation_degrees = rot_deg
	mi.scale = scl
	parent.add_child(mi)
	return mi


func _box(parent: Node3D, size: Vector3, pos: Vector3, mat: Material, rot_deg: Vector3 = Vector3.ZERO) -> MeshInstance3D:
	var m := BoxMesh.new()
	m.size = size
	return _add(parent, m, pos, mat, rot_deg, Vector3.ONE)


func _sphere(parent: Node3D, radius: float, pos: Vector3, mat: Material, scl: Vector3 = Vector3.ONE) -> MeshInstance3D:
	var m := SphereMesh.new()
	m.radius = radius
	m.height = radius * 2.0
	m.radial_segments = 24
	m.rings = 12
	return _add(parent, m, pos, mat, Vector3.ZERO, scl)


func _cyl(parent: Node3D, top_r: float, bot_r: float, h: float, pos: Vector3, mat: Material, rot_deg: Vector3 = Vector3.ZERO) -> MeshInstance3D:
	var m := CylinderMesh.new()
	m.top_radius = top_r
	m.bottom_radius = bot_r
	m.height = h
	m.radial_segments = 20
	m.rings = 1
	return _add(parent, m, pos, mat, rot_deg, Vector3.ONE)


func _flame(parent: Node3D, pos: Vector3, r: float, length: float) -> void:
	var m := CylinderMesh.new()
	m.top_radius = r
	m.bottom_radius = 0.0
	m.height = length
	m.radial_segments = 14
	m.rings = 1
	var mi := MeshInstance3D.new()
	mi.mesh = m
	mi.material_override = mat_flame
	mi.position = pos - Vector3(0, length * 0.5, 0)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.visible = false
	parent.add_child(mi)
	_flames.append(mi)
