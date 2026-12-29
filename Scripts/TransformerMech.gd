extends CharacterBody3D
class_name TransformerMech

## TransformerMech.gd — Drivable & Transformable Giant Mech in the Sky Arena.
## Press [E] near the mech to enter/exit.
## Inside the mech:
##   [WASD]        Move / Drive (camera-relative)
##   [Space]       Jump (Robot Mode)
##   [T]           Transform between Robot Mode and Cyber-Car Mode
##   [LMB / F]     Plasma Cannon (Robot) / Twin Rapid Blasters (Car)
##   [Q]           Seismic Ground Slam AoE Shockwave (Robot Mode)
##   [Shift]       Nitro Turbo Ram (Car Mode)
##   [RMB]         Energy Shield Dome

const WALK_SPEED := 8.5
const CAR_SPEED := 15.5
const NITRO_SPEED := 25.0
const GRAVITY := 22.0
const JUMP_VEL := 9.5
const ENTER_RANGE := 4.8

var _pilot: CharacterBody3D = null
var _pilot_id: int = 0
var _is_car_mode: bool = false
var _visual_yaw: float = 0.0

var _transform_t: float = 0.0
var _fire_cd: float = 0.0
var _slam_cd: float = 0.0
var _shield_t: float = 0.0
var _shield_cd: float = 0.0
var _ram_cd: float = 0.0
var _walk_phase: float = 0.0

var _e_prev: bool = false
var _t_prev: bool = false
var _q_prev: bool = false
var _f_prev: bool = false
var _rmb_prev: bool = false

var _visual: Node3D
var _robot_root: Node3D
var _car_root: Node3D
var _shield_mesh: MeshInstance3D
var _prompt_lbl: Label3D
var _hud_lbl: Label3D
var _wheels: Array[MeshInstance3D] = []
var _leg_l: Node3D
var _leg_r: Node3D
var _arm_l: Node3D
var _arm_r: Node3D
var _nitro_flames: Array[MeshInstance3D] = []


func _ready() -> void:
	collision_layer = 2
	collision_mask = 3
	add_to_group("transformer_mech")

	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(1.8, 3.4, 1.8)
	col.shape = box
	col.position = Vector3(0, 1.7, 0)
	add_child(col)

	_visual = Node3D.new()
	_visual.name = "Visual"
	add_child(_visual)

	_build_robot_mesh()
	_build_car_mesh()
	_build_shield_dome()
	_build_labels()
	_apply_mode_visuals()


func body_eye_height() -> float:
	return 1.2 if _is_car_mode else 2.6


func is_shield_active() -> bool:
	return _shield_t > 0.0


func _physics_process(delta: float) -> void:
	if _fire_cd > 0.0: _fire_cd = maxf(_fire_cd - delta, 0.0)
	if _slam_cd > 0.0: _slam_cd = maxf(_slam_cd - delta, 0.0)
	if _shield_cd > 0.0: _shield_cd = maxf(_shield_cd - delta, 0.0)
	if _ram_cd > 0.0: _ram_cd = maxf(_ram_cd - delta, 0.0)
	if _shield_t > 0.0:
		_shield_t = maxf(_shield_t - delta, 0.0)
		if _shield_mesh:
			_shield_mesh.visible = (_shield_t > 0.0)
			_shield_mesh.rotate_y(1.8 * delta)

	if _transform_t > 0.0:
		_transform_t = maxf(_transform_t - delta, 0.0)
		var pulse := 1.0 + sin(_transform_t * PI * 4.0) * 0.14
		_visual.scale = Vector3.ONE * pulse
		if _transform_t <= 0.0:
			_visual.scale = Vector3.ONE

	_handle_enter_exit()

	if not is_on_floor():
		velocity.y = maxf(velocity.y - GRAVITY * delta, -40.0)

	if _pilot != null and is_instance_valid(_pilot):
		_pilot.global_position = global_position + Vector3(0.0, 1.8, 0.0)
		_drive_mech(delta)
	else:
		velocity.x = move_toward(velocity.x, 0.0, 20.0 * delta)
		velocity.z = move_toward(velocity.z, 0.0, 20.0 * delta)
		_update_nearby_prompt()

	move_and_slide()
	_animate_visuals(delta)


func _handle_enter_exit() -> void:
	var e_down := Input.is_physical_key_pressed(KEY_E)
	var e_just := e_down and not _e_prev
	_e_prev = e_down
	if not e_just:
		return

	if _pilot != null and is_instance_valid(_pilot):
		_exit_mech()
		return

	var best_p: CharacterBody3D = null
	var best_d := ENTER_RANGE
	for grp in ["p1_body_3d", "p2_body_3d"]:
		for node in get_tree().get_nodes_in_group(grp):
			if node is CharacterBody3D and not bool(node.get("is_idle_clone")):
				if node.get("ai_controller") != null:
					continue
				var d := global_position.distance_to(node.global_position)
				if d < best_d:
					best_d = d
					best_p = node
	if best_p != null:
		_enter_mech(best_p)


func _enter_mech(p: CharacterBody3D) -> void:
	_pilot = p
	_pilot_id = int(p.get("player_id"))
	_pilot.set("in_mech", true)
	_pilot.visible = false
	for child in _pilot.get_children():
		if child is CollisionShape3D:
			child.disabled = true

	var cam := get_viewport().get_camera_3d()
	if cam:
		cam.set("target", self)
		if cam.has_method("snap_to_target"):
			cam.call("snap_to_target")
	if _prompt_lbl:
		_prompt_lbl.visible = false
	if _hud_lbl:
		_hud_lbl.visible = true


func _exit_mech() -> void:
	if _pilot == null or not is_instance_valid(_pilot):
		_pilot = null
		return
	var side := Vector3(cos(_visual_yaw), 0.0, -sin(_visual_yaw)) * 3.0
	_pilot.global_position = global_position + side + Vector3(0.0, 0.5, 0.0)
	_pilot.velocity = Vector3.ZERO
	_pilot.visible = true
	_pilot.set("in_mech", false)
	for child in _pilot.get_children():
		if child is CollisionShape3D:
			child.disabled = false

	var cam := get_viewport().get_camera_3d()
	if cam:
		cam.set("target", _pilot)
		if cam.has_method("snap_to_target"):
			cam.call("snap_to_target")

	_pilot = null
	_pilot_id = 0
	if _hud_lbl:
		_hud_lbl.visible = false


func _drive_mech(delta: float) -> void:
	# Transform toggle [T]
	var t_down := Input.is_physical_key_pressed(KEY_T)
	if t_down and not _t_prev and _transform_t <= 0.0:
		_is_car_mode = not _is_car_mode
		_transform_t = 0.42
		_apply_mode_visuals()
	_t_prev = t_down

	# Camera-relative movement
	var input_dir := Input.get_vector("p1_left", "p1_right", "p1_up", "p1_down")
	var cam := get_viewport().get_camera_3d()
	var move_vec := Vector3.ZERO
	if cam:
		var cf := -cam.global_transform.basis.z
		var cr := cam.global_transform.basis.x
		cf.y = 0.0
		cr.y = 0.0
		if cf.length_squared() > 0.001: cf = cf.normalized()
		if cr.length_squared() > 0.001: cr = cr.normalized()
		move_vec = (cr * input_dir.x - cf * input_dir.y).normalized()

	var nitro := _is_car_mode and Input.is_physical_key_pressed(KEY_SHIFT) and move_vec.length_squared() > 0.01
	for f in _nitro_flames:
		f.visible = nitro

	var top_spd := NITRO_SPEED if nitro else (CAR_SPEED if _is_car_mode else WALK_SPEED)
	var accel := 18.0 if _is_car_mode else 24.0
	if move_vec.length_squared() > 0.01:
		velocity.x = move_toward(velocity.x, move_vec.x * top_spd, accel * delta)
		velocity.z = move_toward(velocity.z, move_vec.z * top_spd, accel * delta)
		var want_yaw := atan2(-move_vec.x, -move_vec.z)
		_visual_yaw = lerp_angle(_visual_yaw, want_yaw, clampf(8.0 * delta, 0.0, 1.0))
	else:
		velocity.x = move_toward(velocity.x, 0.0, 22.0 * delta)
		velocity.z = move_toward(velocity.z, 0.0, 22.0 * delta)

	_visual.rotation.y = _visual_yaw

	# Jump in Robot Mode [Space]
	if not _is_car_mode and is_on_floor() and Input.is_physical_key_pressed(KEY_SPACE):
		velocity.y = JUMP_VEL

	# Power 1: Plasma Cannon / Twin Blasters [LMB or F]
	var f_down := Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT) or Input.is_physical_key_pressed(KEY_F)
	if f_down and _fire_cd <= 0.0:
		_fire_weapon()
	_f_prev = f_down

	# Power 2: Seismic Ground Slam [Q] (Robot Mode)
	var q_down := Input.is_physical_key_pressed(KEY_Q)
	if q_down and not _q_prev and not _is_car_mode and _slam_cd <= 0.0:
		_do_ground_slam()
	_q_prev = q_down

	# Power 3: Nitro Turbo Ram (Car Mode)
	if nitro and _ram_cd <= 0.0:
		_check_nitro_ram()

	# Power 4: Energy Shield Dome [RMB]
	var rmb_down := Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT)
	if rmb_down and not _rmb_prev and _shield_cd <= 0.0:
		_shield_t = 3.0
		_shield_cd = 6.0
		if _shield_mesh:
			_shield_mesh.visible = true
	_rmb_prev = rmb_down

	if _hud_lbl:
		var mode_txt := "CAR MODE" if _is_car_mode else "ROBOT MODE"
		_hud_lbl.text = "%s | [T] Transform  [E] Exit  [LMB] Fire  [Q] Slam  [Shift] Nitro  [RMB] Shield" % mode_txt


func _fire_weapon() -> void:
	_fire_cd = 0.22 if _is_car_mode else 0.55
	var dmg := 14.0 if _is_car_mode else 28.0
	var cam := get_viewport().get_camera_3d()
	var dir := -cam.global_transform.basis.z.normalized() if cam else Vector3(-sin(_visual_yaw), 0.0, -cos(_visual_yaw))
	var origin := global_position + Vector3(0.0, 1.3 if _is_car_mode else 2.6, 0.0) + dir * 1.4
	var end_pos := origin + dir * 60.0

	var space := get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.create(origin, end_pos)
	var exc := [get_rid()]
	if _pilot:
		exc.append(_pilot.get_rid())
	q.exclude = exc
	var hit := space.intersect_ray(q)
	if hit:
		end_pos = hit.position
		var collider = hit.collider
		if collider is CharacterBody3D and collider != _pilot:
			var tid = collider.get("player_id")
			if tid != null and GameManager:
				GameManager.apply_damage(int(tid), dmg)
			collider.velocity += dir * (8.0 if _is_car_mode else 14.0) + Vector3.UP * 4.0

	_spawn_laser_beam(origin, end_pos, Color(0.2, 0.9, 1.0) if _is_car_mode else Color(1.0, 0.35, 0.15))
	if cam and cam.has_method("shake_fire"):
		cam.call("shake_fire")


func _do_ground_slam() -> void:
	_slam_cd = 4.0
	velocity.y = 5.5
	_spawn_shockwave(global_position + Vector3(0.0, 0.15, 0.0))
	var enemy_grp := "p2_body_3d" if _pilot_id == 1 else "p1_body_3d"
	for node in get_tree().get_nodes_in_group(enemy_grp):
		if node is CharacterBody3D and node != _pilot:
			var d := global_position.distance_to(node.global_position)
			if d <= 9.0:
				if GameManager:
					GameManager.apply_damage(int(node.get("player_id")), 32.0)
				var push: Vector3 = (node as Node3D).global_position - global_position
				push.y = 0.0
				push = push.normalized() if push.length_squared() > 0.01 else Vector3.FORWARD
				node.velocity += push * 16.0 + Vector3.UP * 9.0


func _check_nitro_ram() -> void:
	var enemy_grp := "p2_body_3d" if _pilot_id == 1 else "p1_body_3d"
	for node in get_tree().get_nodes_in_group(enemy_grp):
		if node is CharacterBody3D and node != _pilot:
			if global_position.distance_to(node.global_position) <= 2.8:
				_ram_cd = 1.0
				if GameManager:
					GameManager.apply_damage(int(node.get("player_id")), 26.0)
				var fwd := Vector3(-sin(_visual_yaw), 0.0, -cos(_visual_yaw))
				node.velocity += fwd * 22.0 + Vector3.UP * 10.0
				break


func _update_nearby_prompt() -> void:
	if _prompt_lbl == null:
		return
	var near := false
	for grp in ["p1_body_3d", "p2_body_3d"]:
		for node in get_tree().get_nodes_in_group(grp):
			if node is CharacterBody3D and not bool(node.get("is_idle_clone")) and node.get("ai_controller") == null:
				if global_position.distance_to(node.global_position) < ENTER_RANGE:
					near = true
	_prompt_lbl.visible = near
	_prompt_lbl.text = "[E] ENTER TRANSFORMER MECH" if near else ""


func _animate_visuals(delta: float) -> void:
	var hspd := Vector2(velocity.x, velocity.z).length()
	if _is_car_mode:
		for w in _wheels:
			w.rotate_x(-hspd * delta * 1.4)
	else:
		if hspd > 0.5:
			_walk_phase += delta * hspd * 1.3
			var sw := sin(_walk_phase) * 0.45
			if _leg_l: _leg_l.rotation.x = sw
			if _leg_r: _leg_r.rotation.x = -sw
			if _arm_l: _arm_l.rotation.x = -sw * 0.7
			if _arm_r: _arm_r.rotation.x = sw * 0.7
		else:
			for limb in [_leg_l, _leg_r, _arm_l, _arm_r]:
				if limb:
					limb.rotation.x = lerp(limb.rotation.x, 0.0, 10.0 * delta)


func _apply_mode_visuals() -> void:
	if _robot_root: _robot_root.visible = not _is_car_mode
	if _car_root: _car_root.visible = _is_car_mode


func _build_robot_mesh() -> void:
	_robot_root = Node3D.new()
	_visual.add_child(_robot_root)

	var body_mat := _mat(Color(0.14, 0.18, 0.28), 0.7, 0.25)
	var trim_mat := _mat(Color(0.95, 0.45, 0.1), 0.6, 0.3)
	var dark_mat := _mat(Color(0.06, 0.07, 0.1), 0.5, 0.5)
	var glow_mat := _emis(Color(0.2, 0.85, 1.0), 2.2)

	# Torso + Head + Shoulder Cannons
	_box(_robot_root, Vector3(1.5, 1.3, 0.9), Vector3(0, 2.3, 0), body_mat)
	_box(_robot_root, Vector3(0.5, 0.5, 0.15), Vector3(0, 2.35, -0.45), glow_mat)
	_box(_robot_root, Vector3(0.65, 0.55, 0.6), Vector3(0, 3.25, 0), body_mat)
	_box(_robot_root, Vector3(0.5, 0.16, 0.1), Vector3(0, 3.28, -0.32), glow_mat)
	_box(_robot_root, Vector3(0.35, 0.35, 1.3), Vector3(-0.95, 3.0, -0.2), trim_mat)
	_box(_robot_root, Vector3(0.35, 0.35, 1.3), Vector3( 0.95, 3.0, -0.2), trim_mat)

	# Arms
	_arm_l = Node3D.new(); _arm_l.position = Vector3(-1.05, 2.75, 0); _robot_root.add_child(_arm_l)
	_box(_arm_l, Vector3(0.45, 1.3, 0.45), Vector3(0, -0.55, 0), dark_mat)
	_arm_r = Node3D.new(); _arm_r.position = Vector3(1.05, 2.75, 0); _robot_root.add_child(_arm_r)
	_box(_arm_r, Vector3(0.45, 1.3, 0.45), Vector3(0, -0.55, 0), dark_mat)

	# Legs
	_leg_l = Node3D.new(); _leg_l.position = Vector3(-0.48, 1.65, 0); _robot_root.add_child(_leg_l)
	_box(_leg_l, Vector3(0.55, 1.55, 0.65), Vector3(0, -0.8, 0), trim_mat)
	_leg_r = Node3D.new(); _leg_r.position = Vector3(0.48, 1.65, 0); _robot_root.add_child(_leg_r)
	_box(_leg_r, Vector3(0.55, 1.55, 0.65), Vector3(0, -0.8, 0), trim_mat)


func _build_car_mesh() -> void:
	_car_root = Node3D.new()
	_visual.add_child(_car_root)

	var hull_mat := _mat(Color(0.14, 0.18, 0.28), 0.8, 0.2)
	var trim_mat := _mat(Color(0.95, 0.45, 0.1), 0.6, 0.3)
	var wheel_mat := _mat(Color(0.05, 0.05, 0.07), 0.2, 0.8)
	var glow_cyan := _emis(Color(0.2, 0.85, 1.0), 2.4)
	var flame_mat := _emis(Color(1.0, 0.5, 0.1), 3.0)

	# Chassis & Cabin
	_box(_car_root, Vector3(2.1, 0.75, 4.4), Vector3(0, 0.75, 0), hull_mat)
	_box(_car_root, Vector3(1.6, 0.55, 2.0), Vector3(0, 1.35, 0.2), trim_mat)
	_box(_car_root, Vector3(1.7, 0.18, 0.12), Vector3(0, 0.8, -2.22), glow_cyan)
	# Twin hood blasters
	_box(_car_root, Vector3(0.18, 0.18, 0.9), Vector3(-0.55, 1.7, -0.3), hull_mat)
	_box(_car_root, Vector3(0.18, 0.18, 0.9), Vector3( 0.55, 1.7, -0.3), hull_mat)

	# 4 Wheels
	for wx in [-1.15, 1.15]:
		for wz in [-1.4, 1.4]:
			var wm := MeshInstance3D.new()
			var cm := CylinderMesh.new()
			cm.top_radius = 0.48
			cm.bottom_radius = 0.48
			cm.height = 0.35
			cm.radial_segments = 14
			cm.material = wheel_mat
			wm.mesh = cm
			wm.position = Vector3(wx, 0.48, wz)
			wm.rotation_degrees = Vector3(0, 0, 90)
			_car_root.add_child(wm)
			_wheels.append(wm)

	# Nitro exhaust flames
	for fx in [-0.5, 0.5]:
		var fm := MeshInstance3D.new()
		var cm := CylinderMesh.new()
		cm.top_radius = 0.02
		cm.bottom_radius = 0.22
		cm.height = 1.4
		cm.radial_segments = 8
		cm.material = flame_mat
		fm.mesh = cm
		fm.position = Vector3(fx, 0.75, 2.9)
		fm.rotation_degrees = Vector3(90, 0, 0)
		fm.visible = false
		_car_root.add_child(fm)
		_nitro_flames.append(fm)


func _build_shield_dome() -> void:
	_shield_mesh = MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = 2.8
	sm.height = 5.6
	sm.radial_segments = 16
	sm.rings = 8
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.2, 0.85, 1.0, 0.25)
	mat.emission_enabled = true
	mat.emission = Color(0.2, 0.85, 1.0)
	mat.emission_energy_multiplier = 1.4
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	sm.material = mat
	_shield_mesh.mesh = sm
	_shield_mesh.position = Vector3(0, 1.8, 0)
	_shield_mesh.visible = false
	add_child(_shield_mesh)


func _build_labels() -> void:
	_prompt_lbl = Label3D.new()
	_prompt_lbl.position = Vector3(0, 4.3, 0)
	_prompt_lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_prompt_lbl.font_size = 42
	_prompt_lbl.modulate = Color(0.2, 0.95, 1.0)
	_prompt_lbl.visible = false
	add_child(_prompt_lbl)

	_hud_lbl = Label3D.new()
	_hud_lbl.position = Vector3(0, 4.3, 0)
	_hud_lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_hud_lbl.font_size = 28
	_hud_lbl.modulate = Color(1.0, 0.85, 0.25)
	_hud_lbl.visible = false
	add_child(_hud_lbl)


func _spawn_laser_beam(from_pos: Vector3, to_pos: Vector3, col: Color) -> void:
	var dist := from_pos.distance_to(to_pos)
	if dist < 0.05:
		return
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(0.14, 0.14, dist)
	bm.material = _emis(col, 3.0)
	mi.mesh = bm
	get_parent().add_child(mi)
	mi.global_position = (from_pos + to_pos) * 0.5
	mi.look_at(to_pos, Vector3.UP)
	get_tree().create_timer(0.09).timeout.connect(mi.queue_free)


func _spawn_shockwave(pos: Vector3) -> void:
	var mi := MeshInstance3D.new()
	var cm := CylinderMesh.new()
	cm.top_radius = 1.0
	cm.bottom_radius = 1.0
	cm.height = 0.25
	cm.radial_segments = 20
	var mat := _emis(Color(0.2, 0.9, 1.0), 2.5)
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.albedo_color.a = 0.55
	cm.material = mat
	mi.mesh = cm
	get_parent().add_child(mi)
	mi.global_position = pos
	var tw := get_tree().create_tween()
	tw.tween_property(mi, "scale", Vector3(8.5, 0.4, 8.5), 0.35)
	tw.parallel().tween_property(mat, "albedo_color:a", 0.0, 0.35)
	tw.tween_callback(mi.queue_free)


func _box(parent: Node3D, sz: Vector3, offset: Vector3, mat: StandardMaterial3D) -> void:
	var mi := MeshInstance3D.new()
	var m := BoxMesh.new()
	m.size = sz
	m.material = mat
	mi.mesh = m
	mi.position = offset
	parent.add_child(mi)


func _mat(c: Color, metallic: float, roughness: float) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.metallic = metallic
	m.roughness = roughness
	return m


func _emis(c: Color, energy: float) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.emission_enabled = true
	m.emission = c
	m.emission_energy_multiplier = energy
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	return m
