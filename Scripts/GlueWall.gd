extends Node3D
## Glue Wall — Blue's 3D defence, modelled on Free Fire's Gloo Wall.
##
##   • F5 (human Blue) / AIController (AI Blue): a wall pops up a short distance in
##     FRONT of Blue, facing the way he looks (Player3D picks the spot).
##   • Free Fire ice look: faceted cyan-blue glacial slab, jagged crystal border
##     and base spikes, glowing white frost veins, white spiderweb cracks that
##     deepen as durability drops, and an ice-shard burst when it breaks.
##   • Solid cover for BOTH sides: layer-1 StaticBody blocks Iron Man's repulsor rays,
##     line-of-sight rays and movement for everyone (FF: your wall blocks your shots too).
##   • Own durability (MAX_HP): every hit cracks it in 3 visible stages and it
##     shatters when the durability is gone. It also melts on its own after LIFETIME s
##     (blinking during the last WARN_TIME seconds).
##   • CoL twist: anything that touches the frozen Pym gel (other than the owner)
##     gets glued — speed cut + boost off — while it stays in contact.
##   • Max walls alive is enforced by Player3D (Free Fire: 3 — the 4th shatters the oldest).

const WIDTH := 3.0
const HEIGHT := 2.4
const THICK := 0.32
const MAX_HP := 200.0
const LIFETIME := 22.0
const WARN_TIME := 2.5
const GLUE_TIME := 0.40

static var _ice_tex: ImageTexture = null
static var _next_wall_id: int = 1

var wall_id: int = 0          # unique authority-assigned id for NetBus sync
var owner_id: int = 2
var owner_pid: int = 2        # alias for owner_id (replicated field name)
var born: int = 0            # Time.get_ticks_msec() at spawn - Player3D evicts the oldest
var life: float = LIFETIME
var hp: float = MAX_HP
var crack_stage: int = 0     # alias of _crack_stage for replicated snapshots
var body: StaticBody3D
var _area: Area3D
var _mat: StandardMaterial3D
var _t: float = 0.0
var _hit_flash: float = 0.0
var _ending: bool = false
var _cracks: Array = []
var _crack_stage: int = 0
var _tw: Tween
var portal_open: bool = false
var portal_target: int = 0   # 0 = Same Arena, 1 = Other Arena
var _portal_lbl: Label3D = null
var _portal_ring: MeshInstance3D = null


## Procedural glacial ice texture: Voronoi facets + frost veins + cyan depth glow.
## Built once and shared by every wall in the session.
static func _make_ice_texture() -> ImageTexture:
	if _ice_tex != null:
		return _ice_tex
	const W := 384
	const H := 320
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261229
	var pts: Array = []
	var scaled: Array = []
	for i in 34:
		var p := Vector2(rng.randf(), rng.randf())
		pts.append(p)
		scaled.append(Vector2(p.x * 1.25, p.y))
	var shades: Array = []
	for i in pts.size():
		shades.append(0.62 + rng.randf() * 0.62)
	var img := Image.create(W, H, false, Image.FORMAT_RGBA8)
	for y in H:
		var v: float = float(y) / float(H - 1)
		for x in W:
			var u: float = float(x) / float(W - 1)
			var q := Vector2(u * 1.25, v)
			var d1: float = 9.0
			var d2: float = 9.0
			var i1: int = 0
			var i2: int = 0
			for i in scaled.size():
				var p: Vector2 = scaled[i]
				var d: float = q.distance_squared_to(p)
				if d < d1:
					d2 = d1; i2 = i1
					d1 = d; i1 = i
				elif d < d2:
					d2 = d; i2 = i
			# exact distance to the bisector of the two nearest cells:
			# avoids the huge white wedges at triple junctions
			var sep: float = maxf(scaled[i1].distance_to(scaled[i2]), 0.0001)
			var edge: float = (d2 - d1) / (2.0 * sep)
			var vein: float = 1.0 - smoothstep(0.0008, 0.0045, edge)
			var frost: float = (1.0 - smoothstep(0.004, 0.020, edge)) * 0.12
			var shade: float = float(shades[i1])
			# vertical gradient: deep glacier blue at the floor, cyan up top
			var top: float = pow(1.0 - v, 1.25)
			var r: float = lerpf(0.010, 0.055, top) * shade
			var g: float = lerpf(0.14, 0.50, top) * shade
			var b: float = lerpf(0.32, 0.76, top) * shade
			# subtle frosted rim + soft inner glow
			var rim: float = maxf(absf(u - 0.5) * 2.0, absf(v - 0.5) * 2.0)
			var glow: float = smoothstep(0.88, 1.0, rim) * 0.16
			var core: float = exp(-((u - 0.5) * (u - 0.5) * 2.2 + (v - 0.55) * (v - 0.55) * 3.0)) * 0.08
			var frost_add: float = vein * 0.42 + frost + glow * 0.14 + core * 0.03
			r += frost_add * 0.75
			g += frost_add * 0.92
			b += frost_add * 1.00
			var speck: float = float((x * 73856093 ^ y * 19349663) & 255) / 255.0
			if speck > 0.996:
				r += 0.24; g += 0.30; b += 0.34
			var a: float = clampf(0.91 + glow * 0.08 + vein * 0.02, 0.0, 1.0)
			img.set_pixel(x, y, Color(clampf(r, 0.0, 1.0), clampf(g, 0.0, 1.0), clampf(b, 0.0, 1.0), a))
	_ice_tex = ImageTexture.create_from_image(img)
	return _ice_tex


func _add_mesh(mesh: Mesh, mat: Material, pos: Vector3, rot: Vector3 = Vector3.ZERO, sc: Vector3 = Vector3.ONE, parent: Node = self) -> MeshInstance3D:
	var m := MeshInstance3D.new()
	m.mesh = mesh
	m.material_override = mat
	m.position = pos
	m.rotation = rot
	m.scale = sc
	parent.add_child(m)
	return m


## One jagged fracture segment on both faces: dark outline + bright white core.
func _add_crack_segment(p: Node3D, a: Vector2, b: Vector2, w: float, zs: float, zc: float, cmat: Material, smat: Material) -> void:
	var d: Vector2 = b - a
	if d.length() < 0.02:
		return
	var mid: Vector2 = (a + b) * 0.5
	var ang: float = d.angle()
	for sgn in [1.0, -1.0]:
		var sm := BoxMesh.new()
		sm.size = Vector3(d.length() + w, w * 2.1, 0.010)
		_add_mesh(sm, smat, Vector3(mid.x, mid.y, sgn * zs), Vector3(0.0, 0.0, ang), Vector3.ONE, p)
		var wm := BoxMesh.new()
		wm.size = Vector3(d.length() + w * 0.6, w, 0.010)
		_add_mesh(wm, cmat, Vector3(mid.x, mid.y, sgn * zc), Vector3(0.0, 0.0, ang), Vector3.ONE, p)


func _ready() -> void:
	born = Time.get_ticks_msec()
	if wall_id <= 0:
		wall_id = _allocate_id()
	if owner_pid == 2 and owner_id != 2:
		owner_pid = owner_id
	elif owner_id == 2 and owner_pid != 2:
		owner_id = owner_pid
	add_to_group("glue_walls_3d")
	var tex: ImageTexture = _make_ice_texture()
	var rng := RandomNumberGenerator.new()
	rng.seed = born

	_mat = StandardMaterial3D.new()
	_mat.albedo_texture = tex
	_mat.albedo_color = Color(0.78, 0.94, 1.0, 1.0)
	_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_mat.emission_enabled = true
	_mat.emission = Color(0.10, 0.55, 0.85)
	_mat.emission_texture = tex
	_mat.emission_energy_multiplier = 0.16
	_mat.roughness = 0.24
	_mat.metallic = 0.02
	_mat.cull_mode = BaseMaterial3D.CULL_DISABLED

	var rim_mat := StandardMaterial3D.new()
	rim_mat.albedo_color = Color(0.30, 0.68, 0.88, 0.95)
	rim_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	rim_mat.emission_enabled = true
	rim_mat.emission = Color(0.20, 0.72, 0.95)
	rim_mat.emission_energy_multiplier = 0.28
	rim_mat.roughness = 0.20
	rim_mat.metallic = 0.06

	var shard_mat := StandardMaterial3D.new()
	shard_mat.albedo_color = Color(0.48, 0.82, 0.96, 0.86)
	shard_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	shard_mat.emission_enabled = true
	shard_mat.emission = Color(0.22, 0.70, 0.95)
	shard_mat.emission_energy_multiplier = 0.22
	shard_mat.roughness = 0.22

	# ── collision: layer-1 StaticBody blocks rays/LOS/movement for both sides ──
	add_to_group("glue_walls")
	body = StaticBody3D.new()
	body.name = "Body"
	body.collision_layer = 1
	body.collision_mask = 0
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(WIDTH, HEIGHT, THICK)
	cs.shape = box
	cs.position = Vector3(0.0, HEIGHT * 0.5, 0.0)
	body.add_child(cs)
	add_child(body)

	# ── main glacial ice slab ──
	var mesh := BoxMesh.new()
	mesh.size = Vector3(WIDTH, HEIGHT, THICK)
	_add_mesh(mesh, _mat, Vector3(0.0, HEIGHT * 0.5, 0.0))

	# ── frosted frame bars ──
	var bar_l := BoxMesh.new(); bar_l.size = Vector3(0.055, HEIGHT + 0.04, THICK + 0.04)
	var bar_h := BoxMesh.new(); bar_h.size = Vector3(WIDTH + 0.06, 0.055, THICK + 0.04)
	var bar_b := BoxMesh.new(); bar_b.size = Vector3(WIDTH + 0.06, 0.045, THICK + 0.04)
	_add_mesh(bar_l, rim_mat, Vector3(-WIDTH * 0.5, HEIGHT * 0.5, 0.0))
	_add_mesh(bar_l, rim_mat, Vector3(WIDTH * 0.5, HEIGHT * 0.5, 0.0))
	_add_mesh(bar_h, rim_mat, Vector3(0.0, HEIGHT + 0.02, 0.0))
	_add_mesh(bar_b, rim_mat, Vector3(0.0, 0.04, 0.0))

	# ── jagged crystalline chunks all around the rim (Free Fire's irregular ice edge) ──
	var chunk := CylinderMesh.new()
	chunk.top_radius = 0.09
	chunk.bottom_radius = 0.20
	chunk.height = 0.44
	chunk.radial_segments = 5
	chunk.rings = 1
	var edges: Array = []
	for i in 6:
		edges.append([-WIDTH * 0.5, 0.20 + float(i) * (HEIGHT - 0.34) / 5.0, -1.57])
		edges.append([WIDTH * 0.5, 0.20 + float(i) * (HEIGHT - 0.34) / 5.0, 1.57])
	for i in 7:
		edges.append([-WIDTH * 0.5 + 0.12 + float(i) * (WIDTH - 0.24) / 6.0, HEIGHT + 0.02, 0.0])
	for e in edges:
		var out_x: float = -0.02 if float(e[0]) < -0.1 else (0.02 if float(e[0]) > 0.1 else 0.0)
		var pos := Vector3(float(e[0]) + out_x + rng.randf_range(-0.08, 0.08), float(e[1]) + rng.randf_range(-0.09, 0.09), rng.randf_range(-0.12, 0.12))
		var rot := Vector3(rng.randf_range(-0.40, 0.40), rng.randf_range(0.0, TAU), float(e[2]) + rng.randf_range(-0.55, 0.55))
		var sc := Vector3(rng.randf_range(0.65, 1.55), rng.randf_range(0.65, 1.85), rng.randf_range(0.80, 1.35))
		_add_mesh(chunk, shard_mat, pos, rot, sc)

	# ── jagged ice spikes along the base, protruding in front & behind ──
	var spike := CylinderMesh.new()
	spike.top_radius = 0.0
	spike.bottom_radius = 0.13
	spike.height = 0.72
	spike.radial_segments = 4
	spike.rings = 1
	for i in 20:
		var zface: float = THICK * 0.5 + 0.045
		if i % 2 == 1:
			zface = -zface
		var pos := Vector3(-WIDTH * 0.5 + 0.08 + float(i / 2) * (WIDTH - 0.16) / 9.0 + rng.randf_range(-0.06, 0.06), rng.randf_range(0.14, 0.30), zface + rng.randf_range(-0.04, 0.04))
		var rot := Vector3(rng.randf_range(-0.22, 0.22), rng.randf_range(0.0, TAU), rng.randf_range(-0.30, 0.30))
		var sc := Vector3(rng.randf_range(0.60, 1.15), rng.randf_range(0.55, 1.15), rng.randf_range(0.75, 1.20))
		_add_mesh(spike, shard_mat, pos, rot, sc)

	# ── base frost rubble at the foot of the wall ──
	for i in 7:
		var rm := BoxMesh.new()
		rm.size = Vector3(rng.randf_range(0.22, 0.44), rng.randf_range(0.09, 0.18), rng.randf_range(0.18, 0.34))
		var zside: float = THICK * 0.5 + 0.20
		if i % 2 == 1:
			zside = -zside
		_add_mesh(rm, shard_mat, Vector3(rng.randf_range(-WIDTH * 0.5, WIDTH * 0.5), 0.05, zside), Vector3(0.0, rng.randf_range(0.0, TAU), rng.randf_range(-0.3, 0.3)))

	# ── white glowing spiderweb cracks, revealed in 3 stages by damage_wall() ──
	# Thin plates just OUTSIDE both faces so transparent sorting never buries them.
	var crack_mat := StandardMaterial3D.new()
	crack_mat.albedo_color = Color(0.98, 1.0, 1.0, 1.0)
	crack_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	crack_mat.emission_enabled = true
	crack_mat.emission = Color(0.88, 0.98, 1.0)
	crack_mat.emission_energy_multiplier = 1.05
	crack_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	crack_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	var crack_shadow := StandardMaterial3D.new()
	crack_shadow.albedo_color = Color(0.005, 0.06, 0.16, 0.92)
	crack_shadow.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	crack_shadow.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	crack_shadow.cull_mode = BaseMaterial3D.CULL_DISABLED
	var crack_defs := [
		[-0.62, 1.72, 0.55, 1.28], [0.68, 1.08, -0.70, 1.25],
		[-0.22, 0.82, 1.05, 1.05], [0.72, 0.62, -0.40, 1.15],
		[-0.96, 1.25, -1.00, 0.95], [0.18, 1.82, 0.85, 0.90],
	]
	var z_shadow: float = THICK * 0.5 + 0.009
	var z_core: float = THICK * 0.5 + 0.022
	for cd in crack_defs:
		var cm := Node3D.new()
		cm.position = Vector3(float(cd[0]), float(cd[1]), 0.0)
		cm.rotation.z = float(cd[2])
		add_child(cm)
		var clen: float = float(cd[3])
		var jp: Array = []
		for j in 4:
			var t: float = float(j) / 3.0 - 0.5
			jp.append(Vector2(t * clen, rng.randf_range(-0.065, 0.065)))
		for j in 3:
			var w: float = 0.025 if j == 1 else (0.021 if j == 2 else 0.014)
			_add_crack_segment(cm, jp[j], jp[j + 1], w, z_shadow, z_core, crack_mat, crack_shadow)
		# forked offshoot from an interior joint
		var fi: int = 1 if rng.randf() > 0.5 else 2
		var fb: Vector2 = jp[fi]
		var fdir: Vector2 = (jp[fi + 1] - jp[fi]).normalized().rotated(0.62 if rng.randf() > 0.5 else -0.62)
		var ftip: Vector2 = fb + fdir * (clen * rng.randf_range(0.28, 0.44))
		_add_crack_segment(cm, fb, ftip, 0.015, z_shadow, z_core, crack_mat, crack_shadow)
		cm.visible = false
		_cracks.append(cm)

	# ── Pym-gel touch area (CoL twist) ──
	_area = Area3D.new()
	_area.name = "GlueArea"
	_area.collision_layer = 0
	_area.collision_mask = 2
	_area.monitorable = false
	var acs := CollisionShape3D.new()
	var abox := BoxShape3D.new()
	abox.size = Vector3(WIDTH + 0.2, HEIGHT + 0.4, THICK + 1.5)
	acs.shape = abox
	acs.position = Vector3(0.0, HEIGHT * 0.5, 0.0)
	_area.add_child(acs)
	add_child(_area)

	# Free Fire pop-up: the wall snaps up out of the floor.
	scale = Vector3(0.78, 0.05, 1.0)
	_tw = create_tween()
	_tw.tween_property(self, "scale", Vector3.ONE, 0.20).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	if crack_stage > 0:
		_crack_stage = -1
		_update_cracks()


static func _allocate_id() -> int:
	var id: int = _next_wall_id
	_next_wall_id += 1
	return id


func setup_wall(id: int, pid: int, new_hp: float, new_life: float, new_stage: int, at_pos: Vector3, at_yaw: float) -> void:
	wall_id = id
	if wall_id >= _next_wall_id:
		_next_wall_id = wall_id + 1
	owner_id = pid
	owner_pid = pid
	hp = maxf(new_hp, 0.0)
	life = maxf(new_life, 0.0)
	crack_stage = clampi(new_stage, 0, 3)
	global_position = Vector3(at_pos.x, at_pos.y, at_pos.z)
	rotation.y = at_yaw
	_crack_stage = -1
	_update_cracks()
	if hp <= 0.0:
		shatter()


func serialize() -> Dictionary:
	return {
		"wall_id": wall_id,
		"owner_pid": owner_pid,
		"owner_id": owner_id,
		"hp": hp,
		"life": life,
		"crack_stage": _crack_stage,
		"pos": global_position,
		"yaw": rotation.y,
		"born": born,
	}


func apply_remote_hit(new_hp: float, new_stage: int) -> void:
	if _ending:
		return
	hp = clampf(new_hp, 0.0, MAX_HP)
	_hit_flash = 1.0
	crack_stage = clampi(new_stage, 0, 3)
	_crack_stage = -1
	_update_cracks()
	if hp <= 0.0:
		shatter()


static func find_by_id(wall_id: int, tree: SceneTree) -> Node:
	if wall_id <= 0 or tree == null:
		return null
	for w in tree.get_nodes_in_group("glue_walls_3d"):
		if is_instance_valid(w) and int(w.get("wall_id")) == wall_id:
			return w
	return null


## Weapon / blast damage. Returns true when this hit broke the wall.
func damage_wall(amount: float) -> bool:
	if _ending or amount <= 0.0:
		return false
	hp = maxf(hp - amount, 0.0)
	_hit_flash = 1.0
	_update_cracks()
	if hp <= 0.0:
		shatter()
		return true
	return false


## Remove the wall right now (durability gone, evicted by a newer wall, round reset).
func shatter() -> void:
	if _ending:
		return
	_ending = true
	set_physics_process(false)
	remove_from_group("glue_walls_3d")
	remove_from_group("glue_walls")
	if body != null:
		body.collision_layer = 0
		body.collision_mask = 0
	_area.collision_mask = 0
	_spawn_shards()
	if _tw != null and _tw.is_valid():
		_tw.kill()
	_tw = create_tween()
	_tw.tween_property(self, "scale", Vector3(1.10, 0.03, 1.10), 0.16).set_ease(Tween.EASE_IN)
	_tw.tween_callback(queue_free)


## Ice-shard burst: small glacial fragments fly outward when the wall breaks.
func _spawn_shards() -> void:
	var host: Node = get_parent()
	if host == null:
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = Time.get_ticks_usec()
	var sm := StandardMaterial3D.new()
	sm.albedo_color = Color(0.65, 0.94, 1.0, 0.85)
	sm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	sm.emission_enabled = true
	sm.emission = Color(0.32, 0.88, 1.0)
	sm.emission_energy_multiplier = 0.9
	var sh := CylinderMesh.new()
	sh.top_radius = 0.0
	sh.bottom_radius = 0.09
	sh.height = 0.28
	sh.radial_segments = 4
	var origin: Vector3 = global_position
	var basis_rot: Basis = global_transform.basis
	for i in 18:
		var m := MeshInstance3D.new()
		m.mesh = sh
		m.material_override = sm
		host.add_child(m)
		var p0: Vector3 = origin + basis_rot * Vector3(rng.randf_range(-WIDTH * 0.48, WIDTH * 0.48), rng.randf_range(0.15, HEIGHT - 0.1), rng.randf_range(-0.1, 0.1))
		m.global_position = p0
		m.scale = Vector3(rng.randf_range(0.6, 1.5), rng.randf_range(0.7, 1.7), rng.randf_range(0.6, 1.4))
		var vel: Vector3 = basis_rot * Vector3(rng.randf_range(-3.2, 3.2), rng.randf_range(1.5, 4.6), rng.randf_range(-3.0, 3.0))
		var spin: Vector3 = Vector3(rng.randf_range(-9.0, 9.0), rng.randf_range(-9.0, 9.0), rng.randf_range(-9.0, 9.0))
		var target: Vector3 = p0 + vel * 0.48 + Vector3.DOWN * (4.9 * 0.48 * 0.48)
		var tw := m.create_tween()
		tw.set_parallel(true)
		tw.tween_property(m, "global_position", target, 0.48).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
		tw.tween_property(m, "rotation", m.rotation + spin, 0.48)
		tw.tween_property(m, "scale", Vector3.ZERO, 0.48).set_delay(0.22)
		tw.chain().tween_callback(m.queue_free)
		get_tree().create_timer(0.65).timeout.connect(func():
			if is_instance_valid(m):
				m.queue_free()
		)


func hp_ratio() -> float:
	return hp / MAX_HP


func remaining() -> float:
	return life


func _update_cracks() -> void:
	var r: float = hp / MAX_HP
	var want: int = 0
	if r <= 0.72:
		want = 1
	if r <= 0.45:
		want = 2
	if r <= 0.20:
		want = 3
	if want == _crack_stage:
		return
	_crack_stage = want
	crack_stage = want
	for i in _cracks.size():
		(_cracks[i] as Node3D).visible = i < want * 2


func _physics_process(delta: float) -> void:
	if _ending:
		return
	_t += delta
	life -= delta
	if life <= 0.0:
		shatter()
		return
	if _hit_flash > 0.0:
		_hit_flash = maxf(_hit_flash - delta * 6.0, 0.0)
		_mat.emission_energy_multiplier = 0.16 + 0.85 * _hit_flash
	# blink while it is nearly broken or about to melt
	if life <= WARN_TIME or hp <= MAX_HP * 0.2:
		_mat.albedo_color.a = 0.45 + 0.45 * absf(sin(_t * 14.0))
	for b in _area.get_overlapping_bodies():
		if b != null and is_instance_valid(b) and b.has_method("apply_glue"):
			if int(b.get("player_id")) != owner_pid:
				b.call("apply_glue", GLUE_TIME)
	if portal_open and _portal_ring != null and is_instance_valid(_portal_ring):
		_portal_ring.rotate_z(2.4 * delta)


func set_portal_hint(show_hint: bool) -> void:
	if portal_open:
		return
	if _portal_lbl == null:
		if not show_hint:
			return
		_ensure_portal_visuals()
	_portal_lbl.visible = show_hint
	if show_hint:
		_portal_lbl.text = "[P] OPEN PORTAL"
		_portal_lbl.modulate = Color(0.55, 0.90, 1.0)


func set_portal_open(open: bool, cross_used: bool, target_mode: int = -1) -> void:
	portal_open = open
	if target_mode >= 0:
		portal_target = target_mode
	if cross_used and portal_target == 1:
		portal_target = 0
	if open:
		_ensure_portal_visuals()
	if _portal_ring != null:
		_portal_ring.visible = open
	if _portal_lbl != null:
		_portal_lbl.visible = open
		if open:
			var dest_txt := "OTHER ARENA (1x)" if portal_target == 1 else "SAME ARENA"
			_portal_lbl.text = "[WALK IN] -> " + dest_txt + "  |  [P] SWITCH/CLOSE"
			_portal_lbl.modulate = Color(0.75, 0.45, 1.0) if portal_target == 1 else Color(0.35, 0.95, 1.0)


func _ensure_portal_visuals() -> void:
	if _portal_ring == null:
		_portal_ring = MeshInstance3D.new()
		var tm := TorusMesh.new()
		tm.inner_radius = 0.72
		tm.outer_radius = 0.92
		tm.rings = 16
		tm.ring_segments = 12
		var pmat := StandardMaterial3D.new()
		pmat.albedo_color = Color(0.65, 0.30, 1.0, 0.85)
		pmat.emission_enabled = true
		pmat.emission = Color(0.55, 0.25, 1.0)
		pmat.emission_energy_multiplier = 2.4
		pmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		tm.material = pmat
		_portal_ring.mesh = tm
		_portal_ring.position = Vector3(0.0, HEIGHT * 0.5, 0.0)
		_portal_ring.rotation_degrees = Vector3(90.0, 0.0, 0.0)
		_portal_ring.visible = false
		add_child(_portal_ring)
	if _portal_lbl == null:
		_portal_lbl = Label3D.new()
		_portal_lbl.position = Vector3(0.0, HEIGHT + 0.55, 0.0)
		_portal_lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		_portal_lbl.font_size = 34
		_portal_lbl.visible = false
		add_child(_portal_lbl)
