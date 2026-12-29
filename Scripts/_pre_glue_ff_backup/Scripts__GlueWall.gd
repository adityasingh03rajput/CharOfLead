extends Node3D
## Glue Wall — Blue's 3D defence (F5 for human Blue, AIController for AI Blue).
## A sticky Pym-gel slab planted at the crosshair: a solid layer-1 barrier that
## stops Iron Man's repulsor rays / line of sight, and glues any enemy body that
## touches it (speed cut, boost off). 2 walls alive at once, each melts after 8 s.

const WIDTH := 3.2
const HEIGHT := 2.6
const THICK := 0.36
const LIFETIME := 8.0
const GLUE_TIME := 0.40

var owner_id: int = 2
var life: float = LIFETIME
var body: StaticBody3D
var _area: Area3D
var _mat: StandardMaterial3D
var _t: float = 0.0
var _ending: bool = false


func _ready() -> void:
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
		Vector3(-1.15, 0.16, 0.10), Vector3(-0.45, 0.12, -0.14), Vector3(0.20, 0.18, 0.12),
		Vector3(0.85, 0.13, -0.10), Vector3(1.30, 0.15, 0.06),
		Vector3(-0.75, 0.95, 0.13), Vector3(0.65, 1.35, -0.13), Vector3(0.10, 1.85, 0.14),
	]
	for p in spots:
		var b := MeshInstance3D.new()
		b.mesh = blob_mesh
		b.material_override = _mat
		b.position = p
		add_child(b)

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

	scale = Vector3(0.25, 0.08, 0.25)
	var tw := create_tween()
	tw.tween_property(self, "scale", Vector3.ONE, 0.22).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)


func _physics_process(delta: float) -> void:
	_t += delta
	life -= delta
	if life <= 1.3:
		# blink before it melts
		_mat.albedo_color.a = 0.28 + 0.27 * absf(sin(_t * 14.0))
	if life <= 0.0:
		if not _ending:
			_ending = true
			set_physics_process(false)
			var tw := create_tween()
			tw.tween_property(self, "scale", Vector3(1.15, 0.03, 1.15), 0.2).set_ease(Tween.EASE_IN)
			tw.tween_callback(queue_free)
		return
	for b in _area.get_overlapping_bodies():
		if b != null and is_instance_valid(b) and b.has_method("apply_glue"):
			if b.get("player_id") != owner_id:
				b.call("apply_glue", GLUE_TIME)


func remaining() -> float:
	return life
