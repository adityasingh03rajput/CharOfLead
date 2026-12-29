extends Node3D
## Glue Wall — Blue's 3D defence, modelled on Free Fire's Gloo Wall.
##
##   • F5 (human Blue) / AIController (AI Blue): a wall pops up a short distance in
##     FRONT of Blue, facing the way he looks (Player3D picks the spot).
##   • Solid cover for BOTH sides: layer-1 StaticBody blocks Iron Man's repulsor rays,
##     line-of-sight rays and movement for everyone (FF: your wall blocks your shots too).
##   • Own durability (MAX_HP): every hit cracks it in 3 visible stages and it
##     shatters when the durability is gone. It also melts on its own after LIFETIME s
##     (blinking during the last WARN_TIME seconds).
##   • CoL twist: anything that touches the Pym gel (other than the owner) gets glued —
##     speed cut + boost off — while it stays in contact.
##   • Max walls alive is enforced by Player3D (Free Fire: 3 — the 4th shatters the oldest).

const WIDTH := 3.0
const HEIGHT := 2.4
const THICK := 0.32
const MAX_HP := 200.0
const LIFETIME := 22.0
const WARN_TIME := 2.5
const GLUE_TIME := 0.40

var owner_id: int = 2
var born: int = 0            # Time.get_ticks_msec() at spawn - Player3D evicts the oldest
var life: float = LIFETIME
var hp: float = MAX_HP
var body: StaticBody3D
var _area: Area3D
var _mat: StandardMaterial3D
var _t: float = 0.0
var _hit_flash: float = 0.0
var _ending: bool = false
var _cracks: Array = []
var _crack_stage: int = 0
var _tw: Tween


func _ready() -> void:
	born = Time.get_ticks_msec()
	add_to_group("glue_walls_3d")
	_mat = StandardMaterial3D.new()
	_mat.albedo_color = Color(0.56, 1.0, 0.30, 0.55)
	_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_mat.emission_enabled = true
	_mat.emission = Color(0.30, 0.85, 0.18)
	_mat.emission_energy_multiplier = 0.55
	_mat.roughness = 0.12
	_mat.cull_mode = BaseMaterial3D.CULL_DISABLED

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

	var mi := MeshInstance3D.new()
	var mesh := BoxMesh.new()
	mesh.size = Vector3(WIDTH, HEIGHT, THICK)
	mi.mesh = mesh
	mi.material_override = _mat
	mi.position = Vector3(0.0, HEIGHT * 0.5, 0.0)
	add_child(mi)

	# glue blobs / drips along the bottom edge and a few on the face
	var blob_mesh := SphereMesh.new()
	blob_mesh.radius = 0.24
	blob_mesh.height = 0.48
	blob_mesh.radial_segments = 10
	blob_mesh.rings = 5
	var spots := [
		Vector3(-1.05, 0.16, 0.10), Vector3(-0.42, 0.12, -0.14), Vector3(0.20, 0.18, 0.12),
		Vector3(0.80, 0.13, -0.10), Vector3(1.20, 0.15, 0.06),
		Vector3(-0.70, 0.95, 0.13), Vector3(0.60, 1.35, -0.13), Vector3(0.10, 1.75, 0.14),
	]
	for p in spots:
		var b := MeshInstance3D.new()
		b.mesh = blob_mesh
		b.material_override = _mat
		b.position = p
		add_child(b)

	# crack lines: 2 per damage stage, revealed as the durability drops
	var crack_mat := StandardMaterial3D.new()
	crack_mat.albedo_color = Color(0.03, 0.05, 0.03, 0.92)
	crack_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	crack_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	crack_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	var crack_defs := [
		[-0.85, 1.80, 0.55, 1.5], [0.70, 1.10, -0.70, 1.2],
		[-0.25, 0.70, 1.05, 1.0], [1.00, 0.45, -0.40, 1.3],
		[-1.00, 1.25, -1.00, 0.9], [0.20, 1.95, 0.85, 0.8],
	]
	for cd in crack_defs:
		var cm := MeshInstance3D.new()
		var cb := BoxMesh.new()
		cb.size = Vector3(float(cd[3]), 0.045, THICK + 0.02)
		cm.mesh = cb
		cm.material_override = crack_mat
		cm.position = Vector3(float(cd[0]), float(cd[1]), 0.0)
		cm.rotation.z = float(cd[2])
		cm.visible = false
		add_child(cm)
		_cracks.append(cm)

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
	scale = Vector3(0.72, 0.05, 1.0)
	_tw = create_tween()
	_tw.tween_property(self, "scale", Vector3.ONE, 0.20).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)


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
	if body != null:
		body.collision_layer = 0
		body.collision_mask = 0
	_area.collision_mask = 0
	if _tw != null and _tw.is_valid():
		_tw.kill()
	_tw = create_tween()
	_tw.tween_property(self, "scale", Vector3(1.12, 0.04, 1.12), 0.16).set_ease(Tween.EASE_IN)
	_tw.tween_callback(queue_free)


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
	for i in _cracks.size():
		(_cracks[i] as MeshInstance3D).visible = i < want * 2


func _physics_process(delta: float) -> void:
	if _ending:
		return
	_t += delta
	life -= delta
	if _hit_flash > 0.0:
		_hit_flash = maxf(_hit_flash - delta * 6.0, 0.0)
		_mat.emission_energy_multiplier = 0.55 + 1.4 * _hit_flash
	# blink while it is nearly broken or about to melt
	if life <= WARN_TIME or hp <= MAX_HP * 0.2:
		_mat.albedo_color.a = 0.28 + 0.27 * absf(sin(_t * 14.0))
	if life <= 0.0:
		shatter()
		return
	for b in _area.get_overlapping_bodies():
		if b != null and is_instance_valid(b) and b.has_method("apply_glue"):
			if b.get("player_id") != owner_id:
				b.call("apply_glue", GLUE_TIME)
