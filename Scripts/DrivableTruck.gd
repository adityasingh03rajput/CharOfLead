extends CharacterBody3D
## DrivableTruck.gd — Drivable & armed controller for Assets/Veh_GreenCrane.glb.
##
## Either player (P1 Red or P2 Blue) can enter the truck in State A (3D), drive it
## with their own direction controls (from GameManager Control Settings), boost
## with Run, ram the opponent, and fire heavy explosive plasma/fire cannon shells.

const MAX_SPEED := 9.8
const BOOST_SPEED := 15.0
const REVERSE_SPEED := 6.0
const ACCEL := 18.0
const BRAKE := 24.0
const TURN_RATE := 2.35
const WHEEL_RADIUS := 0.505
const ENTER_RANGE := 4.2

const FIRE_COOLDOWN := 0.55
const SHELL_SPEED := 42.0
const SHELL_DMG_MAX := 34.0
const SHELL_DMG_MIN := 14.0
const SHELL_RADIUS := 3.4
const WALL_SHELL_DMG := 48.0
const RAM_DMG := 16.0
const RAM_CD := 1.0

var driver_id: int = 0
var driver_node: CharacterBody3D = null
var _visual_yaw: float = 0.0
var _speed: float = 0.0
var _boosting: bool = false
var _fire_cd: float = 0.0
var _ram_cd: float = 0.0
var _recoil: float = 0.0
var _enter_prev: Dictionary = {1: false, 2: false}
var _fire_prev: bool = false
var _spawn_pos: Vector3 = Vector3(8.6, 0.0, 9.9)
var _spawn_yaw_deg: float = 90.0

var _model: Node3D
var _wheel_rl: Node3D
var _wheel_rr: Node3D
var _wheel_fl: Node3D
var _wheel_fr: Node3D
var _sock_fl: Node3D
var _sock_fr: Node3D
var _slew: Node3D
var _cannon_pivot: Node3D
var _barrel: Node3D
var _muzzle_pt: Node3D
var _muzzle_light: OmniLight3D
var _ring_mat: StandardMaterial3D
var _prompt: Label3D
var _shells: Array = []


func setup(scene_path: String, spawn_pos: Vector3, yaw_deg: float) -> bool:
	_spawn_pos = spawn_pos
	_spawn_yaw_deg = yaw_deg
	if not ResourceLoader.exists(scene_path):
		return false
	var ps := load(scene_path) as PackedScene
	if ps == null:
		return false
	_model = ps.instantiate() as Node3D
	if _model == null:
		return false
	_model.name = "Model"
	add_child(_model)

	# Locate rigged wheels & turret slew node inside Veh_GreenCrane.glb
	_wheel_rl = _model.find_child("Veh_Wheel_RL", true, false) as Node3D
	_wheel_rr = _model.find_child("Veh_Wheel_RR", true, false) as Node3D
	_wheel_fl = _model.find_child("Veh_Wheel_FL", true, false) as Node3D
	_wheel_fr = _model.find_child("Veh_Wheel_FR", true, false) as Node3D
	_sock_fl  = _model.find_child("Veh_WheelSocket_FL", true, false) as Node3D
	_sock_fr  = _model.find_child("Veh_WheelSocket_FR", true, false) as Node3D
	_slew     = _model.find_child("Veh_Slew", true, false) as Node3D

	name = "COL_Vehicle"
	collision_layer = 1
	collision_mask = 1
	floor_max_angle = deg_to_rad(45.0)
	position = spawn_pos
	rotation_degrees = Vector3(0.0, yaw_deg, 0.0)
	_visual_yaw = rotation.y

	var cs := CollisionShape3D.new()
	cs.name = "COL_Vehicle_Shape"
	var box := BoxShape3D.new()
	box.size = Vector3(2.02, 2.00, 3.05)
	cs.shape = box
	cs.position = Vector3(0.0, 1.00, 0.02)
	add_child(cs)

	# Shadowless work-light above the truck so it reads clearly in dark corners
	var lamp := OmniLight3D.new()
	lamp.name = "COL_Vehicle_Lamp"
	lamp.position = Vector3(0.0, 4.1, 0.0)
	lamp.light_color = Color(1.0, 0.92, 0.80)
	lamp.light_energy = 3.2
	lamp.omni_range = 9.0
	lamp.shadow_enabled = false
	add_child(lamp)

	_build_cannon()
	_build_prompt()

	add_to_group("col_vehicle")
	if GameManager:
		if not GameManager.mode_changed.is_connected(_on_mode_changed):
			GameManager.mode_changed.connect(_on_mode_changed)
		if not GameManager.player_died.is_connected(_on_player_died):
			GameManager.player_died.connect(_on_player_died)
		if not GameManager.match_restarted.is_connected(_on_match_restarted):
			GameManager.match_restarted.connect(_on_match_restarted)
	return true


func _build_cannon() -> void:
	_cannon_pivot = Node3D.new()
	_cannon_pivot.name = "TruckCannon"
	_cannon_pivot.position = Vector3(0.0, 1.72, -1.02)
	add_child(_cannon_pivot)

	var metal := StandardMaterial3D.new()
	metal.albedo_color = Color(0.14, 0.16, 0.20)
	metal.metallic = 0.85
	metal.roughness = 0.28

	_ring_mat = StandardMaterial3D.new()
	_ring_mat.albedo_color = Color(1.0, 0.62, 0.16)
	_ring_mat.emission_enabled = true
	_ring_mat.emission = Color(1.0, 0.56, 0.14)
	_ring_mat.emission_energy_multiplier = 2.6

	# Housing mount
	var mount := MeshInstance3D.new()
	var mb := BoxMesh.new()
	mb.size = Vector3(0.56, 0.34, 0.66)
	mount.mesh = mb
	mount.material_override = metal
	_cannon_pivot.add_child(mount)

	# Recoiling twin-ring heavy fire barrel facing forward (-Z)
	_barrel = Node3D.new()
	_barrel.position = Vector3(0.0, 0.04, -0.20)
	_cannon_pivot.add_child(_barrel)

	var tube := MeshInstance3D.new()
	var cm := CylinderMesh.new()
	cm.top_radius = 0.105
	cm.bottom_radius = 0.13
	cm.height = 1.38
	cm.radial_segments = 14
	tube.mesh = cm
	tube.material_override = metal
	tube.rotation_degrees = Vector3(90.0, 0.0, 0.0)
	tube.position = Vector3(0.0, 0.0, -0.68)
	_barrel.add_child(tube)

	for zoff in [-0.45, -0.88, -1.24]:
		var coil := MeshInstance3D.new()
		var rm := CylinderMesh.new()
		rm.top_radius = 0.135
		rm.bottom_radius = 0.135
		rm.height = 0.10
		rm.radial_segments = 14
		coil.mesh = rm
		coil.material_override = _ring_mat
		coil.rotation_degrees = Vector3(90.0, 0.0, 0.0)
		coil.position = Vector3(0.0, 0.0, zoff)
		_barrel.add_child(coil)

	_muzzle_pt = Node3D.new()
	_muzzle_pt.position = Vector3(0.0, 0.0, -1.46)
	_barrel.add_child(_muzzle_pt)

	_muzzle_light = OmniLight3D.new()
	_muzzle_light.position = Vector3(0.0, 0.0, -1.55)
	_muzzle_light.light_color = Color(1.0, 0.62, 0.22)
	_muzzle_light.light_energy = 0.0
	_muzzle_light.omni_range = 8.0
	_muzzle_light.shadow_enabled = false
	_barrel.add_child(_muzzle_light)


func _build_prompt() -> void:
	_prompt = Label3D.new()
	_prompt.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_prompt.position = Vector3(0.0, 3.65, 0.0)
	_prompt.pixel_size = 0.011
	_prompt.font_size = 34
	_prompt.outline_size = 8
	_prompt.outline_modulate = Color(0.02, 0.04, 0.08, 0.92)
	_prompt.modulate = Color(1.0, 0.92, 0.55)
	_prompt.visible = false
	add_child(_prompt)


# CameraController3D compatibility hooks
func body_eye_height() -> float:
	return 2.45


func aegis_flight_state() -> Dictionary:
	return {
		"flying": false,
		"boost": _boosting,
		"speed": absf(_speed),
		"altitude": global_position.y,
	}


func reset_state() -> void:
	if driver_node != null:
		exit_driver()
	_clear_shells()
	global_position = _spawn_pos
	rotation_degrees = Vector3(0.0, _spawn_yaw_deg, 0.0)
	_visual_yaw = rotation.y
	velocity = Vector3.ZERO
	_speed = 0.0
	_boosting = false
	_fire_cd = 0.0
	_ram_cd = 0.0
	_recoil = 0.0
	_update_accent()


func _physics_process(delta: float) -> void:
	_fire_cd = maxf(0.0, _fire_cd - delta)
	_ram_cd = maxf(0.0, _ram_cd - delta)
	_recoil = maxf(0.0, _recoil - delta * 4.5)
	if _barrel:
		_barrel.position.z = -0.20 + _recoil * 0.28
	if _muzzle_light:
		_muzzle_light.light_energy = maxf(0.0, _muzzle_light.light_energy - delta * 30.0)

	_tick_shells(delta)

	if GameManager == null or not GameManager.is_3d_mode:
		if _prompt:
			_prompt.visible = false
		return

	_handle_enter_exit()

	if driver_node != null and is_instance_valid(driver_node):
		_tick_driving(delta)
	else:
		_boosting = false
		_speed = move_toward(_speed, 0.0, BRAKE * delta)
		velocity.x = 0.0
		velocity.z = 0.0
		if not is_on_floor():
			velocity.y = maxf(velocity.y - 20.0 * delta, -30.0)
		else:
			velocity.y = 0.0
		move_and_slide()
		_update_prompt_when_empty()

	_visual_yaw = rotation.y


func _handle_enter_exit() -> void:
	var p1_down := GameManager.is_bound_pressed("p1_vehicle")
	var p2_down := GameManager.is_bound_pressed("p2_vehicle")
	var p1_tap := p1_down and not bool(_enter_prev.get(1, false))
	var p2_tap := p2_down and not bool(_enter_prev.get(2, false))
	_enter_prev[1] = p1_down
	_enter_prev[2] = p2_down

	if driver_node != null and is_instance_valid(driver_node):
		if (driver_id == 1 and p1_tap) or (driver_id == 2 and p2_tap):
			exit_driver()
		return

	# Empty truck — whoever is closest within ENTER_RANGE and taps their key drives it!
	for pair in [[1, p1_tap], [2, p2_tap]]:
		if not bool(pair[1]):
			continue
		var pid: int = int(pair[0])
		var body := _find_live_player(pid)
		if body != null and body.global_position.distance_to(global_position) <= ENTER_RANGE:
			enter_driver(body, pid)
			return


func enter_driver(body: CharacterBody3D, pid: int) -> bool:
	if body == null or not is_instance_valid(body) or driver_node != null:
		return false
	if bool(body.get("_is_dead")) or bool(body.get("is_idle_clone")):
		return false
	driver_node = body
	driver_id = pid
	_fire_prev = false
	body.set_meta("in_vehicle", true)
	body.set("_flying", false)
	body.set("_boosting", false)
	body.velocity = Vector3.ZERO
	body.visible = false
	# Disable player collision while seated inside the cab
	var cs := body.get_node_or_null("CollisionShape3D") as CollisionShape3D
	if cs:
		cs.disabled = true
	body.global_position = global_position + Vector3(0.0, 1.8, 0.0)
	_switch_camera_to(self, pid)
	_update_accent()
	return true


func exit_driver() -> void:
	if driver_node == null:
		return
	var body := driver_node
	var pid := driver_id
	driver_node = null
	driver_id = 0
	_boosting = false
	if is_instance_valid(body):
		body.set_meta("in_vehicle", false)
		body.visible = true
		var cs := body.get_node_or_null("CollisionShape3D") as CollisionShape3D
		if cs:
			cs.disabled = false
		body.global_position = _find_safe_exit_pos()
		body.velocity = Vector3.ZERO
		_switch_camera_to(body, pid)
	_update_accent()


func _find_safe_exit_pos() -> Vector3:
	var right := global_transform.basis.x
	var fwd := -global_transform.basis.z
	var offsets: Array[Vector3] = [
		-right * 2.1,
		right * 2.1,
		-fwd * 2.8,
		fwd * 2.8,
	]
	var space := get_world_3d().direct_space_state
	for off in offsets:
		var cand := global_position + off + Vector3(0.0, 0.9, 0.0)
		cand.x = clampf(cand.x, -11.2, 11.2)
		cand.z = clampf(cand.z, -11.2, 11.2)
		if space == null:
			return cand
		var q := PhysicsRayQueryParameters3D.create(
			global_position + Vector3(0.0, 1.1, 0.0), cand, 1, [get_rid()]
		)
		if space.intersect_ray(q).is_empty():
			return cand
	return Vector3(clampf(global_position.x, -10.5, 10.5), 1.6, clampf(global_position.z, -10.5, 10.5))


func _tick_driving(delta: float) -> void:
	var prefix := "p1_" if driver_id == 1 else "p2_"
	var throttle := 0.0
	if GameManager.is_bound_pressed(prefix + "up"):
		throttle += 1.0
	if GameManager.is_bound_pressed(prefix + "down"):
		throttle -= 1.0
	var steer := 0.0
	if GameManager.is_bound_pressed(prefix + "left"):
		steer += 1.0
	if GameManager.is_bound_pressed(prefix + "right"):
		steer -= 1.0
	_boosting = GameManager.is_bound_pressed(prefix + "run") and absf(throttle) > 0.05

	var max_fwd := BOOST_SPEED if _boosting else MAX_SPEED
	if throttle > 0.05:
		_speed = move_toward(_speed, max_fwd, ACCEL * delta)
	elif throttle < -0.05:
		_speed = move_toward(_speed, -REVERSE_SPEED, ACCEL * delta)
	else:
		_speed = move_toward(_speed, 0.0, BRAKE * delta)

	# Responsive steering: full pivot allowed even at low speed inside the arena
	var steer_dir := -1.0 if _speed < -0.8 else 1.0
	var turn_scale := 0.72 if absf(_speed) < 0.8 else 1.0
	if absf(steer) > 0.01:
		rotation.y += steer * TURN_RATE * turn_scale * steer_dir * delta

	var fwd := -global_transform.basis.z
	velocity.x = fwd.x * _speed
	velocity.z = fwd.z * _speed
	if not is_on_floor():
		velocity.y = maxf(velocity.y - 20.0 * delta, -30.0)
	else:
		velocity.y = 0.0
	move_and_slide()

	# Keep driver anchored safely inside the cab
	driver_node.global_position = global_position + Vector3(0.0, 1.8, 0.0)

	# Animate steering sockets + wheel roll
	var target_steer_ang := steer * 0.42
	if _sock_fl:
		_sock_fl.rotation.y = lerpf(_sock_fl.rotation.y, target_steer_ang, 10.0 * delta)
	if _sock_fr:
		_sock_fr.rotation.y = lerpf(_sock_fr.rotation.y, target_steer_ang, 10.0 * delta)
	var spin := -(_speed / WHEEL_RADIUS) * delta
	for w in [_wheel_rl, _wheel_rr, _wheel_fl, _wheel_fr]:
		if w:
			(w as Node3D).rotate_x(spin)

	# Subtle crane slew swing when steering
	if _slew:
		_slew.rotation.y = lerpf(_slew.rotation.y, steer * 0.25, 4.0 * delta)

	# Ram opponent when moving fast
	if _ram_cd <= 0.0 and absf(_speed) >= 5.5:
		var other_id := 2 if driver_id == 1 else 1
		var opp := _find_live_player(other_id)
		if opp != null:
			var d := opp.global_position - global_position
			if Vector2(d.x, d.z).length() <= 2.35 and absf(d.y) <= 2.1:
				_ram_cd = RAM_CD
				var push := Vector3(d.x, 0.0, d.z)
				if push.length_squared() < 0.01:
					push = fwd
				opp.velocity += push.normalized() * (10.0 if _boosting else 7.0) + Vector3(0.0, 4.5, 0.0)
				GameManager.apply_damage(other_id, RAM_DMG * (1.35 if _boosting else 1.0), global_position, "truck_ram")
				_shake_cam(0.16)

	# Truck cannon firepower!
	var fire_down := false
	if driver_id == 1:
		fire_down = GameManager.is_bound_pressed("p1_primary") or GameManager.is_bound_pressed("p1_melee")
	else:
		fire_down = GameManager.is_bound_pressed("p2_fire") or GameManager.is_bound_pressed("p1_primary")
	if fire_down and _fire_cd <= 0.0:
		fire_cannon()
	_fire_prev = fire_down

	if _prompt:
		_prompt.visible = true
		var exit_txt := GameManager.binding_to_text("p1_vehicle" if driver_id == 1 else "p2_vehicle")
		var fire_txt := (GameManager.binding_to_text("p1_primary") + "/" + GameManager.binding_to_text("p1_melee")) if driver_id == 1 else GameManager.binding_to_text("p2_fire")
		var tag := "P1 RED" if driver_id == 1 else "P2 BLUE"
		_prompt.text = "%s DRIVING  |  [%s] FIRE  |  [%s] EXIT" % [tag, fire_txt, exit_txt]
		_prompt.modulate = Color(1.0, 0.40, 0.35) if driver_id == 1 else Color(0.40, 0.78, 1.0)


func fire_cannon() -> void:
	if _muzzle_pt == null or driver_id == 0:
		return
	_fire_cd = FIRE_COOLDOWN
	_recoil = 1.0
	if _muzzle_light:
		_muzzle_light.light_energy = 7.5
	_shake_cam(0.11)

	var dir := -global_transform.basis.z
	dir.y = 0.0
	dir = dir.normalized()
	var spawn := _muzzle_pt.global_position
	var col := Color(1.0, 0.36, 0.14) if driver_id == 1 else Color(0.20, 0.78, 1.0)

	var shell := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = 0.22
	sm.height = 0.44
	shell.mesh = sm
	var mat := StandardMaterial3D.new()
	mat.albedo_color = col
	mat.emission_enabled = true
	mat.emission = col
	mat.emission_energy_multiplier = 6.0
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	shell.material_override = mat
	var sl := OmniLight3D.new()
	sl.light_color = col
	sl.light_energy = 3.0
	sl.omni_range = 5.5
	sl.shadow_enabled = false
	shell.add_child(sl)
	get_parent().add_child(shell)
	shell.global_position = spawn

	_shells.append({
		"node": shell,
		"vel": dir * SHELL_SPEED,
		"life": 1.6,
		"owner": driver_id,
		"col": col,
	})


func _tick_shells(delta: float) -> void:
	var space := get_world_3d().direct_space_state
	for i in range(_shells.size() - 1, -1, -1):
		var s: Dictionary = _shells[i]
		var node: Node3D = s["node"]
		if not is_instance_valid(node):
			_shells.remove_at(i)
			continue
		var p0 := node.global_position
		var p1 := p0 + (s["vel"] as Vector3) * delta
		s["life"] = float(s["life"]) - delta
		var hit_pos := Vector3.ZERO
		var hit_found := false

		if space != null:
			var q := PhysicsRayQueryParameters3D.create(p0, p1, 3, [get_rid()])
			var hit := space.intersect_ray(q)
			if not hit.is_empty():
				hit_pos = hit["position"]
				hit_found = true

		# Also check proximity to opponent player
		var opp_id := 2 if int(s["owner"]) == 1 else 1
		var opp := _find_live_player(opp_id)
		if not hit_found and opp != null:
			if p1.distance_to(opp.global_position + Vector3(0.0, 0.9, 0.0)) <= 1.25:
				hit_pos = p1
				hit_found = true

		if hit_found or float(s["life"]) <= 0.0:
			if hit_pos == Vector3.ZERO:
				hit_pos = p1
			_explode_shell(hit_pos, int(s["owner"]), s["col"])
			node.queue_free()
			_shells.remove_at(i)
		else:
			node.global_position = p1


func _explode_shell(pos: Vector3, owner_id: int, col: Color) -> void:
	# Fiery expanding shock ring
	var blast := MeshInstance3D.new()
	var sp := SphereMesh.new()
	sp.radius = 0.45
	sp.height = 0.9
	blast.mesh = sp
	var bm := StandardMaterial3D.new()
	bm.albedo_color = Color(col.r, col.g, col.b, 0.85)
	bm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	bm.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	bm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	bm.emission_enabled = true
	bm.emission = col
	bm.emission_energy_multiplier = 5.5
	blast.material_override = bm
	get_parent().add_child(blast)
	blast.global_position = pos
	var tw := blast.create_tween().set_parallel(true)
	tw.tween_property(blast, "scale", Vector3.ONE * 5.2, 0.28).set_ease(Tween.EASE_OUT)
	tw.tween_property(bm, "albedo_color:a", 0.0, 0.28)
	tw.chain().tween_callback(blast.queue_free)

	# Damage opponent inside blast radius
	var opp_id := 2 if owner_id == 1 else 1
	var opp := _find_live_player(opp_id)
	if opp != null:
		var d := opp.global_position.distance_to(pos)
		if d <= SHELL_RADIUS:
			var dmg := lerpf(SHELL_DMG_MAX, SHELL_DMG_MIN, clampf(d / SHELL_RADIUS, 0.0, 1.0))
			GameManager.apply_damage(opp_id, dmg, pos, "truck_cannon")
			var kdir := (opp.global_position - pos)
			kdir.y = 0.0
			if kdir.length_squared() > 0.01:
				opp.velocity += kdir.normalized() * 8.5 + Vector3(0.0, 4.0, 0.0)

	# Damage nearby Glue Walls
	for g in get_tree().get_nodes_in_group("glue_walls_3d"):
		if is_instance_valid(g) and (g as Node3D).global_position.distance_to(pos) <= SHELL_RADIUS + 0.8:
			if g.has_method("damage_wall"):
				g.call("damage_wall", WALL_SHELL_DMG)


func _clear_shells() -> void:
	for s in _shells:
		var n = s.get("node")
		if n and is_instance_valid(n):
			n.queue_free()
	_shells.clear()


func _update_prompt_when_empty() -> void:
	if _prompt == null:
		return
	var p1 := _find_live_player(1)
	var p2 := _find_live_player(2)
	var near1 := p1 != null and p1.global_position.distance_to(global_position) <= ENTER_RANGE
	var near2 := p2 != null and p2.global_position.distance_to(global_position) <= ENTER_RANGE
	if near1 or near2:
		_prompt.visible = true
		var parts: Array[String] = []
		if near1:
			parts.append("P1: [%s]" % GameManager.binding_to_text("p1_vehicle"))
		if near2:
			parts.append("P2: [%s]" % GameManager.binding_to_text("p2_vehicle"))
		_prompt.text = "DRIVE TRUCK  —  " + "  |  ".join(parts)
		_prompt.modulate = Color(1.0, 0.92, 0.50)
	else:
		_prompt.visible = false


func _update_accent() -> void:
	if _ring_mat == null:
		return
	var col := Color(1.0, 0.58, 0.14)
	if driver_id == 1:
		col = Color(1.0, 0.25, 0.18)
	elif driver_id == 2:
		col = Color(0.18, 0.72, 1.0)
	_ring_mat.albedo_color = col
	_ring_mat.emission = col
	if _muzzle_light:
		_muzzle_light.light_color = col


func _find_live_player(pid: int) -> CharacterBody3D:
	for n in get_tree().get_nodes_in_group("p%d_body_3d" % pid):
		if is_instance_valid(n) and n is CharacterBody3D:
			if not bool(n.get("is_idle_clone")) and not bool(n.get("_is_dead")):
				return n as CharacterBody3D
	return null


func _switch_camera_to(node: Node3D, pid: int) -> void:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	var cur = cam.get("target")
	if cur != null and is_instance_valid(cur):
		var cpid = cur.get("player_id")
		if cur == self or (cpid != null and int(cpid) == pid):
			cam.set("target", node)


func _shake_cam(amt: float) -> void:
	var cam := get_viewport().get_camera_3d()
	if cam and cam.has_method("shake_fire"):
		if amt >= 0.15 and cam.has_method("shake_hit"):
			cam.call("shake_hit")
		else:
			cam.call("shake_fire")


func _on_mode_changed(is_3d: bool) -> void:
	if not is_3d and driver_node != null:
		exit_driver()


func _on_player_died(dead_id: int) -> void:
	if driver_id == dead_id and driver_node != null:
		exit_driver()


func _on_match_restarted() -> void:
	reset_state()
