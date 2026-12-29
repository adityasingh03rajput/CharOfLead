extends Node
## Main.gd — Builds the entire Di-Wall game at runtime.
## This avoids all .tscn parsing issues by constructing the node tree in code.

var env_3d: Node3D
var env_2d: Node2D
var hud: CanvasLayer

# Player references for position resets
var p1_3d: CharacterBody3D
var p2_3d: CharacterBody3D
var p1_2d: CharacterBody2D
var p2_2d: CharacterBody2D

var _hud_crosshair: ColorRect
var ai_controller: Node = null

# Spawn positions
const P1_3D_SPAWN := Vector3(-8, 0.9, 8)
const P2_3D_SPAWN := Vector3(8, 0.9, -8)
const P1_2D_SPAWN := Vector2(-300, 280)
const P2_2D_SPAWN := Vector2(300, -280)

var menu_instance: Node = null

func _ready() -> void:
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	menu_instance = (load("res://Scripts/MainMenu.gd") as GDScript).new()
	add_child(menu_instance)
	menu_instance.play_requested.connect(_start_game)
	
	if "--test-visuals" in OS.get_cmdline_user_args() or "--test-visuals" in OS.get_cmdline_args():
		_run_visual_test_sequence()


func _run_visual_test_sequence() -> void:
	await get_tree().create_timer(0.3).timeout
	_save_screenshot("screenshot_menu.png")
	await get_tree().create_timer(0.3).timeout
	_start_game()
	await get_tree().create_timer(0.5).timeout
	_save_screenshot("screenshot_state_a_3d.png")
	await get_tree().create_timer(0.5).timeout
	GameManager.is_3d_mode = false
	GameManager.mode_changed.emit(false)
	_on_mode_changed(false)
	await get_tree().create_timer(0.5).timeout
	_save_screenshot("screenshot_state_b_2d.png")
	await get_tree().create_timer(0.3).timeout
	get_tree().quit()


func _save_screenshot(filename: String) -> void:
	await RenderingServer.frame_post_draw
	var vp := get_viewport()
	if vp:
		var img := vp.get_texture().get_image()
		if img:
			var path1 := "res://" + filename
			img.save_png(path1)
			var path2 := "C:/Users/Victus/.gemini/antigravity-ide/brain/677cbcc5-5a70-44a7-9ad7-80600f63f5f2/" + filename
			img.save_png(path2)
			print("[VISUAL TEST SCREENSHOT SAVED] ", path1, " & ", path2)


func _start_game() -> void:
	if menu_instance and is_instance_valid(menu_instance):
		menu_instance.queue_free()
		menu_instance = null
	_build_3d_environment()
	_build_2d_environment()
	_build_hud()
	GameManager.mode_changed.connect(_on_mode_changed)
	_on_mode_changed(GameManager.is_3d_mode)
	GameManager.match_restarted.connect(_on_match_restarted)
	if not GameManager.bomb_spawned.is_connected(_spawn_bomb_networked):
		GameManager.bomb_spawned.connect(_spawn_bomb_networked)
	if GameManager.ai_mode:
		_setup_ai()
	if NetworkManager.is_online:
		_setup_network_authorities()
		NetworkManager.notify_client_ready()
		if not NetworkManager.peer_disconnected.is_connected(_on_peer_disconnected):
			NetworkManager.peer_disconnected.connect(_on_peer_disconnected)
		if NetworkManager.is_host and not NetworkManager.client_ready_for_sync.is_connected(_on_client_ready_for_sync):
			NetworkManager.client_ready_for_sync.connect(_on_client_ready_for_sync)


func _on_match_restarted() -> void:
	if p1_3d and p1_3d.has_method("reset_state"): p1_3d.call("reset_state", P1_3D_SPAWN)
	if p2_3d and p2_3d.has_method("reset_state"): p2_3d.call("reset_state", P2_3D_SPAWN)
	if p1_2d and p1_2d.has_method("reset_state"): p1_2d.call("reset_state", P1_2D_SPAWN)
	if p2_2d and p2_2d.has_method("reset_state"): p2_2d.call("reset_state", P2_2D_SPAWN)

	_on_mode_changed(true)
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _on_peer_disconnected() -> void:
	if NetworkManager and NetworkManager.is_host:
		NetworkManager.is_game_started = false
		if hud and hud.has_node("ModeLabel"):
			var lbl = hud.get_node("ModeLabel") as Label
			if lbl:
				lbl.text = "⚠️ PLAYER DISCONNECTED — ROOM STILL OPEN FOR RECONNECT!"
		return
	if NetworkManager:
		NetworkManager.stop()
	get_tree().reload_current_scene()


func _on_client_ready_for_sync(peer_id: int) -> void:
	if not NetworkManager or not NetworkManager.is_host: return
	_setup_network_authorities()
	NetworkManager.is_game_started = true
	_on_mode_changed(GameManager.is_3d_mode)
	
	var is_3d := GameManager.is_3d_mode
	var hp1   := GameManager.get_health(1)
	var hp2   := GameManager.get_health(2)
	var p1_3d_pos := p1_3d.global_position if p1_3d else Vector3.ZERO
	var p2_3d_pos := p2_3d.global_position if p2_3d else Vector3.ZERO
	var p1_2d_pos := p1_2d.global_position if p1_2d else Vector2.ZERO
	var p2_2d_pos := p2_2d.global_position if p2_2d else Vector2.ZERO
	
	if peer_id != 0:
		rpc_id(peer_id, "_rpc_sync_full_match_state", is_3d, hp1, hp2, p1_3d_pos, p2_3d_pos, p1_2d_pos, p2_2d_pos)


@rpc("authority", "call_remote", "reliable")
func _rpc_sync_full_match_state(is_3d: bool, hp1: float, hp2: float, p1_3d_pos: Vector3, p2_3d_pos: Vector3, p1_2d_pos: Vector2, p2_2d_pos: Vector2) -> void:
	GameManager.is_3d_mode = is_3d
	_on_mode_changed(is_3d)
	GameManager._health[1] = hp1
	GameManager._health[2] = hp2
	GameManager.health_changed.emit(1, hp1, GameManager.max_health)
	GameManager.health_changed.emit(2, hp2, GameManager.max_health)
	
	if p1_3d: p1_3d.global_position = p1_3d_pos
	if p2_3d: p2_3d.global_position = p2_3d_pos
	if p1_2d: p1_2d.global_position = p1_2d_pos
	if p2_2d: p2_2d.global_position = p2_2d_pos
	
	NetworkManager.is_game_started = true


func _setup_network_authorities() -> void:
	var host_pid   := NetworkManager.local_pid if NetworkManager.is_host else (3 - NetworkManager.local_pid)
	var client_pid := 3 - host_pid
	var client_peer := (NetworkManager.remote_peer_id if NetworkManager.is_host
			else multiplayer.get_unique_id())

	_node_for_pid_3d(host_pid).set_multiplayer_authority(1)
	_node_for_pid_2d(host_pid).set_multiplayer_authority(1)
	_node_for_pid_3d(client_pid).set_multiplayer_authority(client_peer)
	_node_for_pid_2d(client_pid).set_multiplayer_authority(client_peer)

	var local_3d := _node_for_pid_3d(NetworkManager.local_pid)
	var local_2d := _node_for_pid_2d(NetworkManager.local_pid)

	if env_3d:
		var cam3d = env_3d.get_node_or_null("Camera3D")
		if cam3d:
			cam3d.set("target", local_3d)

	if env_2d:
		var cam2d = env_2d.get_node_or_null("Camera2D")
		if cam2d:
			cam2d.set("target", local_2d)


func _node_for_pid_3d(pid: int) -> Node:
	return p1_3d if pid == 1 else p2_3d


func _node_for_pid_2d(pid: int) -> Node:
	return p1_2d if pid == 1 else p2_2d


func _on_mode_changed(is_3d_mode: bool) -> void:
	# Map player positions between dimensions (Scale: 32 units = 1 meter)
	if is_3d_mode:
		if p1_2d and p1_3d:
			p1_3d.global_position = Vector3(
				clampf(p1_2d.global_position.x / 32.0, -11.5, 11.5),
				0.9,
				clampf(p1_2d.global_position.y / 32.0, -11.5, 11.5)
			)
			# Carry 2D grapple momentum into 3D so a fast zip flings you into the arena.
			var v2 := p1_2d.velocity
			p1_3d.velocity = Vector3(
				clampf(v2.x / 32.0, -12.0, 12.0),
				0.0,
				clampf(v2.y / 32.0, -12.0, 12.0)
			)
		if p2_2d and p2_3d:
			p2_3d.global_position = Vector3(
				clampf(p2_2d.global_position.x / 32.0, -11.5, 11.5),
				0.9,
				clampf(p2_2d.global_position.y / 32.0, -11.5, 11.5)
			)
			var v2b := p2_2d.velocity
			p2_3d.velocity = Vector3(
				clampf(v2b.x / 32.0, -12.0, 12.0),
				0.0,
				clampf(v2b.y / 32.0, -12.0, 12.0)
			)
	else:
		if p1_3d and p1_2d:
			p1_2d.global_position = Vector2(
				clampf(p1_3d.global_position.x * 32.0, -410.0, 410.0),
				clampf(p1_3d.global_position.z * 32.0, -280.0, 280.0)
			)
			p1_2d.velocity = Vector2.ZERO
		if p2_3d and p2_2d:
			p2_2d.global_position = Vector2(
				clampf(p2_3d.global_position.x * 32.0, -410.0, 410.0),
				clampf(p2_3d.global_position.z * 32.0, -280.0, 280.0)
			)
			p2_2d.velocity = Vector2.ZERO

	# Toggle environments

	if env_3d:
		env_3d.visible = is_3d_mode
		env_3d.process_mode = Node.PROCESS_MODE_INHERIT if is_3d_mode else Node.PROCESS_MODE_DISABLED
	if env_2d:
		env_2d.visible = not is_3d_mode
		env_2d.process_mode = Node.PROCESS_MODE_INHERIT if not is_3d_mode else Node.PROCESS_MODE_DISABLED

	if is_3d_mode:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
		if _hud_crosshair:
			_hud_crosshair.visible = true
	else:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		if _hud_crosshair:
			_hud_crosshair.visible = false

# ====================================================================
# 3D ENVIRONMENT
# ====================================================================
func _build_3d_environment() -> void:
	env_3d = Node3D.new()
	env_3d.name = "Environment3D"
	add_child(env_3d)

	# === WORLD ENVIRONMENT (fog, glow, tonemap, ambient, SSAO, SSR) ===
	var we := WorldEnvironment.new()
	var env := Environment.new()

	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.02, 0.03, 0.06)

	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.10, 0.14, 0.24)
	env.ambient_light_energy = 0.5

	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_exposure = 1.15

	# Glow (bloom)
	env.glow_enabled = true
	env.glow_intensity = 0.85
	env.glow_bloom = 0.22
	env.glow_blend_mode = Environment.GLOW_BLEND_MODE_MIX

	# Screen Space Ambient Occlusion (SSAO) for contact shadows
	env.ssao_enabled = true
	env.ssao_radius = 1.2
	env.ssao_intensity = 2.0

	# Screen Space Reflections (SSR) for metallic floor reflections
	env.ssr_enabled = true
	env.ssr_max_steps = 64

	# Fog
	env.fog_enabled = true
	env.fog_light_color = Color(0.04, 0.07, 0.14)
	env.fog_density = 0.012

	we.environment = env
	env_3d.add_child(we)

	# === LIGHTING ===
	# Key light — warm directional shadow caster
	var light := DirectionalLight3D.new()
	light.light_energy = 1.4
	light.light_color = Color(1.0, 0.94, 0.86)
	light.shadow_enabled = true
	light.shadow_blur = 1.2
	light.rotation_degrees = Vector3(-52, 38, 0)
	env_3d.add_child(light)

	# Fill light — cool cyber cyan from opposite side
	var fill := DirectionalLight3D.new()
	fill.light_energy = 0.45
	fill.light_color = Color(0.35, 0.65, 1.0)
	fill.shadow_enabled = false
	fill.rotation_degrees = Vector3(-25, -140, 0)
	env_3d.add_child(fill)

	# Rim light — warm magenta rim highlight
	var rim_light := DirectionalLight3D.new()
	rim_light.light_energy = 0.35
	rim_light.light_color = Color(0.9, 0.3, 0.8)
	rim_light.shadow_enabled = false
	rim_light.rotation_degrees = Vector3(15, 60, 0)
	env_3d.add_child(rim_light)

	# === FLOOR ===
	# Metallic dark floor with reflective specular quality
	var floor_mat := _mat_metallic(Color(0.08, 0.09, 0.13), 0.7, 0.25)
	_add_3d_box_mat(env_3d, Vector3(0, -0.5, 0), Vector3(24, 1, 24), floor_mat)

	# Floor grid lines — glowing cyan emissive grid strips
	var grid_mat := _mat_emissive(Color(0.12, 0.45, 0.85), 0.7)
	for i in range(-12, 13, 3):
		_add_3d_box_mat(env_3d, Vector3(float(i), 0.005, 0), Vector3(0.05, 0.01, 24.0), grid_mat)
		_add_3d_box_mat(env_3d, Vector3(0, 0.005, float(i)), Vector3(24.0, 0.01, 0.05), grid_mat)

	# === WALLS (outer) ===
	var wall_col := Color(0.12, 0.14, 0.20)
	var wall_mat := _mat_metallic(wall_col, 0.4, 0.45)
	_add_3d_box_mat(env_3d, Vector3(0, 2.5, -12.5), Vector3(25, 5, 1), wall_mat)
	_add_3d_box_mat(env_3d, Vector3(0, 2.5, 12.5),  Vector3(25, 5, 1), wall_mat)
	_add_3d_box_mat(env_3d, Vector3(-12.5, 2.5, 0),  Vector3(1, 5, 25), wall_mat)
	_add_3d_box_mat(env_3d, Vector3(12.5, 2.5, 0),   Vector3(1, 5, 25), wall_mat)

	# Wall neon trim
	var trim_red := _mat_emissive(Color(1.0, 0.2, 0.1), 1.6)
	var trim_blue := _mat_emissive(Color(0.15, 0.45, 1.0), 1.6)
	_add_3d_box_mat(env_3d, Vector3(0, 0.05, -12.0),  Vector3(24, 0.1, 0.1), trim_red)
	_add_3d_box_mat(env_3d, Vector3(0, 0.05, 12.0),   Vector3(24, 0.1, 0.1), trim_blue)
	_add_3d_box_mat(env_3d, Vector3(-12.0, 0.05, 0),   Vector3(0.1, 0.1, 24), trim_red)
	_add_3d_box_mat(env_3d, Vector3(12.0, 0.05, 0),    Vector3(0.1, 0.1, 24), trim_blue)

	# Wall top neon caps
	_add_3d_box_mat(env_3d, Vector3(0, 5.02, -12.5), Vector3(25, 0.06, 1.02), trim_red)
	_add_3d_box_mat(env_3d, Vector3(0, 5.02, 12.5),  Vector3(25, 0.06, 1.02), trim_blue)
	_add_3d_box_mat(env_3d, Vector3(-12.5, 5.02, 0), Vector3(1.02, 0.06, 25), trim_red)
	_add_3d_box_mat(env_3d, Vector3(12.5, 5.02, 0),  Vector3(1.02, 0.06, 25), trim_blue)

	# === INNER MAZE WALLS ===
	var inner_mat := _mat_metallic(Color(0.10, 0.12, 0.18), 0.35, 0.5)
	_add_3d_box_mat(env_3d, Vector3(-4, 2, -4), Vector3(8, 4, 1), inner_mat)   # A
	_add_3d_box_mat(env_3d, Vector3(0, 2, 0),   Vector3(1, 4, 9), inner_mat)   # B
	_add_3d_box_mat(env_3d, Vector3(4, 2, 4),   Vector3(8, 4, 1), inner_mat)   # C

	# Inner wall top edge glow
	var edge_mat := _mat_emissive(Color(0.2, 0.7, 1.0), 1.2)
	_add_3d_box_mat(env_3d, Vector3(-4, 4.02, -4), Vector3(8, 0.06, 1.04), edge_mat)
	_add_3d_box_mat(env_3d, Vector3(0, 4.02, 0),   Vector3(1.04, 0.06, 9), edge_mat)
	_add_3d_box_mat(env_3d, Vector3(4, 4.02, 4),   Vector3(8, 0.06, 1.04), edge_mat)

	# Corridor Point Lights for rich dynamic lighting in maze
	_add_point_light_3d(env_3d, Vector3(-4, 2.5, -4), Color(1.0, 0.3, 0.2), 1.8, 6.0)
	_add_point_light_3d(env_3d, Vector3(0, 2.5, 0), Color(0.2, 0.6, 1.0), 1.8, 7.0)
	_add_point_light_3d(env_3d, Vector3(4, 2.5, 4), Color(0.3, 1.0, 0.5), 1.8, 6.0)

	# === SPAWN PADS (Stylized multi-ring glowing platforms) ===
	_build_stylized_spawn_pad(env_3d, Vector3(-8, 0, 8), Color(1.0, 0.15, 0.1))
	_build_stylized_spawn_pad(env_3d, Vector3(8, 0, -8), Color(0.15, 0.45, 1.0))

	# === PLAYERS ===
	p1_3d = _make_player_3d(1, true,  P1_3D_SPAWN, Color(0.85, 0.15, 0.15))
	env_3d.add_child(p1_3d)
	p2_3d = _make_player_3d(2, false, P2_3D_SPAWN, Color(0.20, 0.40, 0.95))
	env_3d.add_child(p2_3d)

	# === CAMERA ===
	# Follows P1 (Red Soldier) by default — V key switches between P1/P2.
	var cam_script := load("res://Scripts/CameraController3D.gd") as GDScript
	var cam := Camera3D.new()
	cam.name = "Camera3D"
	cam.position = Vector3(0, 18, 12)
	cam.rotation_degrees = Vector3(-58, 0, 0)
	cam.set_script(cam_script)
	cam.set("target", p1_3d)
	env_3d.add_child(cam)
	# Wire both players AFTER add_child so _ready has run and the node is live
	cam.call("set_targets", [p1_3d, p2_3d])




func _add_3d_box(parent: Node3D, pos: Vector3, sz: Vector3, col: Color) -> void:
	var body := StaticBody3D.new()
	body.position = pos
	parent.add_child(body)

	var shape := BoxShape3D.new()
	shape.size = sz
	var col_shape := CollisionShape3D.new()
	col_shape.shape = shape
	body.add_child(col_shape)

	var mat := StandardMaterial3D.new()
	mat.albedo_color = col
	var mesh := BoxMesh.new()
	mesh.size = sz
	mesh.material = mat
	var mesh_inst := MeshInstance3D.new()
	mesh_inst.mesh = mesh
	body.add_child(mesh_inst)


func _add_3d_box_mat(parent: Node3D, pos: Vector3, sz: Vector3, mat: StandardMaterial3D) -> void:
	var body := StaticBody3D.new()
	body.position = pos
	parent.add_child(body)

	var shape := BoxShape3D.new()
	shape.size = sz
	var col_shape := CollisionShape3D.new()
	col_shape.shape = shape
	body.add_child(col_shape)

	var mesh := BoxMesh.new()
	mesh.size = sz
	mesh.material = mat
	var mesh_inst := MeshInstance3D.new()
	mesh_inst.mesh = mesh
	body.add_child(mesh_inst)


func _mat_metallic(col: Color, metallic: float, roughness: float) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = col
	m.metallic = metallic
	m.roughness = roughness
	return m


func _mat_emissive(col: Color, energy: float) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = col
	m.emission_enabled = true
	m.emission = col
	m.emission_energy_multiplier = energy
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	return m


func _add_point_light_3d(parent: Node3D, pos: Vector3, col: Color, energy: float, range_dist: float) -> void:
	var pl := OmniLight3D.new()
	pl.position = pos
	pl.light_color = col
	pl.light_energy = energy
	pl.omni_range = range_dist
	pl.shadow_enabled = true
	parent.add_child(pl)


func _build_stylized_spawn_pad(parent: Node3D, pos: Vector3, team_col: Color) -> void:
	var pad_node := Node3D.new()
	pad_node.position = pos
	parent.add_child(pad_node)

	# Base metallic platform
	var base_mat := _mat_metallic(Color(0.12, 0.14, 0.2), 0.8, 0.2)
	_add_3d_box_mat(pad_node, Vector3(0, 0.02, 0), Vector3(3.2, 0.04, 3.2), base_mat)

	# Outer glowing ring trim
	var ring_mat := _mat_emissive(team_col, 1.8)
	_add_3d_box_mat(pad_node, Vector3(0, 0.03, -1.5), Vector3(3.2, 0.02, 0.1), ring_mat)
	_add_3d_box_mat(pad_node, Vector3(0, 0.03, 1.5),  Vector3(3.2, 0.02, 0.1), ring_mat)
	_add_3d_box_mat(pad_node, Vector3(-1.5, 0.03, 0), Vector3(0.1, 0.02, 3.2), ring_mat)
	_add_3d_box_mat(pad_node, Vector3(1.5, 0.03, 0),  Vector3(0.1, 0.02, 3.2), ring_mat)

	# Inner glowing emblem core
	var core_mat := _mat_emissive(team_col.lightened(0.2), 2.2)
	_add_3d_box_mat(pad_node, Vector3(0, 0.04, 0), Vector3(1.2, 0.02, 1.2), core_mat)

	# Vertical beacon light
	var light := OmniLight3D.new()
	light.position = Vector3(0, 0.8, 0)
	light.light_color = team_col
	light.light_energy = 2.2
	light.omni_range = 4.5
	pad_node.add_child(light)


func _make_player_3d(pid: int, hunter: bool, pos: Vector3, col: Color) -> CharacterBody3D:
	var script := load("res://Scripts/Player3D.gd") as GDScript
	var player := CharacterBody3D.new()
	player.name = "Player%d_3D" % pid
	player.position = pos
	player.set_script(script)
	player.set("player_id", pid)
	player.set("is_hunter", hunter)
	
	player.collision_layer = 2
	player.collision_mask = 3
	player.add_to_group("p%d_body_3d" % pid)

	var cap_shape := CapsuleShape3D.new()
	cap_shape.radius = 0.25
	cap_shape.height = 1.8
	var cs := CollisionShape3D.new()
	cs.shape = cap_shape
	# Capsule origin is at center. Height=1.8 means half=0.9.
	# Position at 0.9 puts the bottom of the capsule exactly at Y=0 (the floor).
	cs.position = Vector3(0, 0.9, 0)
	player.add_child(cs)

	# The visible body is a procedural humanoid rig built by Player3D.gd itself
	# (see _build_rig) — no placeholder mesh needed here.
	return player

# ====================================================================
# 2D ENVIRONMENT
# ====================================================================
func _build_2d_environment() -> void:
	env_2d = Node2D.new()
	env_2d.name = "Environment2D"
	add_child(env_2d)

	# --- 2D Cyber Grid Backdrop ---
	var bg_box := ColorRect.new()
	bg_box.size = Vector2(1600, 1200)
	bg_box.position = Vector2(-800, -600)
	bg_box.color = Color(0.02, 0.03, 0.07)
	env_2d.add_child(bg_box)

	# Grid lines in 2D
	for x in range(-700, 701, 70):
		var line := ColorRect.new()
		line.size = Vector2(2, 1200)
		line.position = Vector2(float(x), -600)
		line.color = Color(0.08, 0.2, 0.4, 0.25)
		env_2d.add_child(line)

	for y in range(-500, 501, 70):
		var line := ColorRect.new()
		line.size = Vector2(1600, 2)
		line.position = Vector2(-800, float(y))
		line.color = Color(0.08, 0.2, 0.4, 0.25)
		env_2d.add_child(line)

	var wall_col := Color(0.10, 0.12, 0.18)
	var border_col := Color(0.15, 0.5, 0.95)

	# --- Outer box ---
	_add_2d_wall_neon(env_2d, Vector2(0, 320), Vector2(900, 32), wall_col, border_col)    # floor
	_add_2d_wall_neon(env_2d, Vector2(0, -320), Vector2(900, 32), wall_col, border_col)   # ceiling
	_add_2d_wall_neon(env_2d, Vector2(-450, 0), Vector2(32, 672), wall_col, border_col)   # left
	_add_2d_wall_neon(env_2d, Vector2(450, 0), Vector2(32, 672), wall_col, border_col)    # right

	# --- Inner maze walls ---
	_add_2d_wall_neon(env_2d, Vector2(-128, -128), Vector2(256, 32), wall_col, Color(0.9, 0.3, 0.2)) # A
	_add_2d_wall_neon(env_2d, Vector2(0, 0), Vector2(32, 288), wall_col, border_col)                   # B
	_add_2d_wall_neon(env_2d, Vector2(128, 128), Vector2(256, 32), wall_col, Color(0.2, 0.9, 0.4))   # C

	# --- Player 1 (Red Soldier — unarmed in 2D) ---
	p1_2d = _make_player_2d(1, false, P1_2D_SPAWN, Color(0.85, 0.15, 0.15))
	env_2d.add_child(p1_2d)
	_add_2d_player_glow(p1_2d, Color(1.0, 0.2, 0.15))

	# --- Player 2 (Blue Assassin — armed in 2D) ---
	p2_2d = _make_player_2d(2, true, P2_2D_SPAWN, Color(0.20, 0.40, 1.0))
	env_2d.add_child(p2_2d)
	_add_2d_player_glow(p2_2d, Color(0.2, 0.6, 1.0))

	# --- 2D Camera ---
	var cam2d_script := load("res://Scripts/CameraController2D.gd") as GDScript
	var cam2d := Camera2D.new()
	cam2d.name = "Camera2D"
	cam2d.zoom = Vector2(0.75, 0.75)
	cam2d.set_script(cam2d_script)
	cam2d.set("target", p2_2d)
	env_2d.add_child(cam2d)


func _add_2d_wall_neon(parent: Node2D, pos: Vector2, sz: Vector2, col: Color, neon_col: Color) -> void:
	var body := StaticBody2D.new()
	body.position = pos
	parent.add_child(body)

	var rect_shape := RectangleShape2D.new()
	rect_shape.size = sz
	var cs := CollisionShape2D.new()
	cs.shape = rect_shape
	body.add_child(cs)

	# Main wall block
	var vis := ColorRect.new()
	vis.size = sz
	vis.position = -sz * 0.5
	vis.color = col
	body.add_child(vis)

	# Outer glowing neon border lines
	var border := ReferenceRect.new()
	border.size = sz
	border.position = -sz * 0.5
	border.border_color = neon_col
	border.border_width = 2.0
	border.editor_only = false
	body.add_child(border)


func _add_2d_player_glow(parent: Node2D, glow_col: Color) -> void:
	var glow := PointLight2D.new()
	glow.name = "GlowLight"
	glow.color = glow_col
	glow.energy = 1.4
	glow.texture = _generate_radial_gradient_texture()
	glow.texture_scale = 1.5
	parent.add_child(glow)


func _generate_radial_gradient_texture() -> GradientTexture2D:
	var tex := GradientTexture2D.new()
	var grad := Gradient.new()
	grad.set_color(0, Color(1, 1, 1, 1))
	grad.set_color(1, Color(1, 1, 1, 0))
	tex.gradient = grad
	tex.fill = GradientTexture2D.FILL_RADIAL
	tex.fill_from = Vector2(0.5, 0.5)
	tex.fill_to = Vector2(0.5, 0.0)
	tex.width = 128
	tex.height = 128
	return tex


func _make_player_2d(pid: int, assassin: bool, pos: Vector2, col: Color) -> CharacterBody2D:
	var script := load("res://Scripts/WallWalkingPlayer2D.gd") as GDScript
	var player := CharacterBody2D.new()
	player.name = "Player%d_2D" % pid
	player.position = pos
	player.set_script(script)
	player.set("player_id", pid)
	player.set("is_assassin", assassin)
	
	# Put players on layer 2, collide with walls(1) and players(2)
	player.collision_layer = 2
	player.collision_mask = 3

	var rect_shape := RectangleShape2D.new()
	rect_shape.size = Vector2(32, 60)
	var cs := CollisionShape2D.new()
	cs.shape = rect_shape
	player.add_child(cs)

	var vis := ColorRect.new()
	vis.size = Vector2(32, 60)
	vis.position = Vector2(-16, -30)
	vis.color = col
	player.add_child(vis)

	return player


# ====================================================================
# HUD
# ====================================================================
func _build_hud() -> void:
	var hud_script := load("res://Scripts/HUD.gd") as GDScript
	hud = CanvasLayer.new()
	hud.name = "HUD"
	hud.set_script(hud_script)
	add_child(hud)

	# Flash overlay (full screen, transparent)
	var flash := ColorRect.new()
	flash.name = "Flash"
	flash.anchor_right = 1.0
	flash.anchor_bottom = 1.0
	flash.color = Color(1, 0, 0, 0)
	flash.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud.add_child(flash)

	# Crosshair for 3D Mode
	_hud_crosshair = ColorRect.new()
	_hud_crosshair.name = "Crosshair"
	_hud_crosshair.size = Vector2(4, 4)
	_hud_crosshair.set_anchors_preset(Control.PRESET_CENTER)
	_hud_crosshair.color = Color(1, 1, 1, 0.8)
	_hud_crosshair.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud.add_child(_hud_crosshair)

	# Hit marker (Free Fire style ✕ that pops when a shot connects)
	var hitmarker := Label.new()
	hitmarker.name = "HitMarker"
	hitmarker.text = "✕"
	hitmarker.add_theme_font_size_override("font_size", 44)
	hitmarker.add_theme_color_override("font_color", Color(1, 1, 1, 0.95))
	hitmarker.set_anchors_preset(Control.PRESET_CENTER)
	hitmarker.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hitmarker.visible = false
	hud.add_child(hitmarker)

	# Health Bar Styles (Glassmorphism & Sci-Fi Borders)
	var bg_style := StyleBoxFlat.new()
	bg_style.bg_color = Color(0.06, 0.08, 0.14, 0.85)
	bg_style.border_width_left = 2; bg_style.border_width_right = 2
	bg_style.border_width_top = 2; bg_style.border_width_bottom = 2
	bg_style.border_color = Color(0.2, 0.35, 0.6, 0.5)
	bg_style.corner_radius_top_left = 6; bg_style.corner_radius_top_right = 6
	bg_style.corner_radius_bottom_left = 6; bg_style.corner_radius_bottom_right = 6

	var p1_fill := StyleBoxFlat.new()
	p1_fill.bg_color = Color(0.95, 0.2, 0.15)
	p1_fill.border_width_right = 3
	p1_fill.border_color = Color(1.0, 0.7, 0.2)
	p1_fill.corner_radius_top_left = 6; p1_fill.corner_radius_bottom_left = 6

	var p2_fill := StyleBoxFlat.new()
	p2_fill.bg_color = Color(0.15, 0.5, 1.0)
	p2_fill.border_width_right = 3
	p2_fill.border_color = Color(0.4, 0.9, 1.0)
	p2_fill.corner_radius_top_left = 6; p2_fill.corner_radius_bottom_left = 6

	# P1 Health Container (Left Top)
	var p1_bar := ProgressBar.new()
	p1_bar.name = "P1Bar"
	p1_bar.set_anchors_preset(Control.PRESET_TOP_LEFT)
	p1_bar.position = Vector2(24, 20)
	p1_bar.size = Vector2(320, 26)
	p1_bar.max_value = 100.0
	p1_bar.value = 100.0
	p1_bar.show_percentage = true
	p1_bar.add_theme_stylebox_override("background", bg_style)
	p1_bar.add_theme_stylebox_override("fill", p1_fill)
	hud.add_child(p1_bar)

	var p1_label := Label.new()
	p1_label.text = "P1 — RED SOLDIER"
	p1_label.set_anchors_preset(Control.PRESET_TOP_LEFT)
	p1_label.position = Vector2(24, 50)
	p1_label.add_theme_color_override("font_color", Color(1.0, 0.45, 0.4))
	p1_label.add_theme_font_size_override("font_size", 14)
	hud.add_child(p1_label)

	# P2 Health Container (Right Top)
	var p2_bar := ProgressBar.new()
	p2_bar.name = "P2Bar"
	p2_bar.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	p2_bar.position = Vector2(-344, 20)
	p2_bar.size = Vector2(320, 26)
	p2_bar.max_value = 100.0
	p2_bar.value = 100.0
	p2_bar.show_percentage = true
	p2_bar.add_theme_stylebox_override("background", bg_style)
	p2_bar.add_theme_stylebox_override("fill", p2_fill)
	hud.add_child(p2_bar)

	var p2_label := Label.new()
	p2_label.text = "P2 — BLUE ASSASSIN"
	p2_label.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	p2_label.position = Vector2(-344, 50)
	p2_label.size = Vector2(320, 24)
	p2_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	p2_label.add_theme_color_override("font_color", Color(0.4, 0.75, 1.0))
	p2_label.add_theme_font_size_override("font_size", 14)
	hud.add_child(p2_label)

	# Mode Panel & Banner Container (Center Top)
	var mode_panel := PanelContainer.new()
	mode_panel.name = "ModePanel"
	mode_panel.set_anchors_preset(Control.PRESET_CENTER_TOP)
	mode_panel.position = Vector2(-280, 16)
	mode_panel.size = Vector2(560, 48)

	var banner_style := StyleBoxFlat.new()
	banner_style.bg_color = Color(0.05, 0.07, 0.14, 0.9)
	banner_style.border_width_left = 2; banner_style.border_width_right = 2
	banner_style.border_width_top = 2; banner_style.border_width_bottom = 2
	banner_style.border_color = Color(0.2, 0.6, 1.0, 0.8)
	banner_style.corner_radius_top_left = 10; banner_style.corner_radius_top_right = 10
	banner_style.corner_radius_bottom_left = 10; banner_style.corner_radius_bottom_right = 10
	mode_panel.add_theme_stylebox_override("panel", banner_style)
	hud.add_child(mode_panel)

	var mode_label := Label.new()
	mode_label.name = "ModeLabel"
	mode_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	mode_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	mode_label.add_theme_font_size_override("font_size", 18)
	mode_label.add_theme_color_override("font_color", Color(0.95, 0.95, 1.0))
	mode_label.text = "STATE A — 3D GROUND-WALK"
	mode_panel.add_child(mode_label)

	# Winner Label (center, hidden)
	var winner_label := Label.new()
	winner_label.name = "WinnerLabel"
	winner_label.visible = false
	winner_label.set_anchors_preset(Control.PRESET_CENTER)
	winner_label.position = Vector2(-500, -100)
	winner_label.size = Vector2(1000, 200)
	winner_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	winner_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	winner_label.add_theme_font_size_override("font_size", 80)
	winner_label.text = "PLAYER X WINS!"
	hud.add_child(winner_label)

	# Weapon Pop-up (GTA 5 / Free Fire style gun name banner)
	var pop_panel := PanelContainer.new()
	pop_panel.name = "WeaponPopup"
	pop_panel.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	pop_panel.position = Vector2(-320, -110)
	pop_panel.size = Vector2(280, 65)
	pop_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	pop_panel.visible = false

	var pop_style := StyleBoxFlat.new()
	pop_style.bg_color = Color(0.06, 0.07, 0.1, 0.88)
	pop_style.border_width_left = 4
	pop_style.border_width_top = 1
	pop_style.border_width_right = 1
	pop_style.border_width_bottom = 1
	pop_style.border_color = Color(1.0, 0.7, 0.15, 0.9)
	pop_style.corner_radius_top_left = 6
	pop_style.corner_radius_bottom_left = 6
	pop_style.corner_radius_top_right = 6
	pop_style.corner_radius_bottom_right = 6
	pop_panel.add_theme_stylebox_override("panel", pop_style)

	var pop_margin := MarginContainer.new()
	pop_margin.add_theme_constant_override("margin_left", 12)
	pop_margin.add_theme_constant_override("margin_top", 6)
	pop_margin.add_theme_constant_override("margin_right", 12)
	pop_margin.add_theme_constant_override("margin_bottom", 6)
	pop_panel.add_child(pop_margin)

	var pop_vbox := VBoxContainer.new()
	pop_vbox.alignment = BoxContainer.ALIGNMENT_CENTER
	pop_vbox.add_theme_constant_override("separation", 1)
	pop_margin.add_child(pop_vbox)

	var pop_subtitle := Label.new()
	pop_subtitle.text = "EQUIPPED WEAPON"
	pop_subtitle.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	pop_subtitle.add_theme_font_size_override("font_size", 11)
	pop_subtitle.add_theme_color_override("font_color", Color(1.0, 0.7, 0.2, 0.85))
	pop_vbox.add_child(pop_subtitle)

	var pop_title := Label.new()
	pop_title.name = "Title"
	pop_title.text = "PISTOL"
	pop_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	pop_title.add_theme_font_size_override("font_size", 22)
	pop_title.add_theme_color_override("font_color", Color(1.0, 1.0, 1.0, 1.0))
	pop_vbox.add_child(pop_title)

	hud.add_child(pop_panel)

	# Wire the HUD exports
	hud.set("p1_bar", p1_bar)
	hud.set("p2_bar", p2_bar)
	hud.set("mode_label", mode_label)
	hud.set("winner_label", winner_label)
	hud.set("flash", flash)
	hud.set("hitmarker", hitmarker)
	hud.set("weapon_popup", pop_panel)
	
	# Build the key-help overlay (Shift + ?)
	var help_panel := _build_help_overlay()
	hud.add_child(help_panel)
	hud.call("set_help_panel", help_panel)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed:
		if event.keycode == KEY_R and event.ctrl_pressed:
			if GameManager:
				GameManager.restart()
			else:
				get_tree().reload_current_scene()


func _build_help_overlay() -> PanelContainer:
	var panel := PanelContainer.new()
	panel.name = "HelpPanel"
	panel.visible = false
	panel.set_anchors_preset(Control.PRESET_CENTER)
	panel.position = Vector2(-400, -300)
	panel.size = Vector2(800, 600)
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	
	var bg_style := StyleBoxFlat.new()
	bg_style.bg_color = Color(0.05, 0.05, 0.08, 0.95)
	bg_style.border_width_left = 2
	bg_style.border_width_top = 2
	bg_style.border_width_right = 2
	bg_style.border_width_bottom = 2
	bg_style.border_color = Color(0.3, 0.5, 0.8, 0.8)
	bg_style.corner_radius_top_left = 8
	bg_style.corner_radius_top_right = 8
	bg_style.corner_radius_bottom_left = 8
	bg_style.corner_radius_bottom_right = 8
	panel.add_theme_stylebox_override("panel", bg_style)
	
	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 8)
	panel.add_child(vbox)
	
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 20)
	margin.add_theme_constant_override("margin_top", 20)
	margin.add_theme_constant_override("margin_right", 20)
	margin.add_theme_constant_override("margin_bottom", 20)
	vbox.add_child(margin)
	
	var content := VBoxContainer.new()
	content.add_theme_constant_override("separation", 12)
	margin.add_child(content)
	
	# Title
	var title := Label.new()
	title.text = "CONTROLS"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 36)
	title.add_theme_color_override("font_color", Color(0.3, 0.6, 1.0))
	content.add_child(title)
	
	var spacer1 := Control.new()
	spacer1.custom_minimum_size = Vector2(0, 10)
	content.add_child(spacer1)
	
	# P1 Section
	var p1_title := Label.new()
	p1_title.text = "PLAYER 1 — RED SOLDIER"
	p1_title.add_theme_font_size_override("font_size", 22)
	p1_title.add_theme_color_override("font_color", Color(0.85, 0.15, 0.15))
	content.add_child(p1_title)
	
	_add_help_line(content, "WASD", "Move")
	_add_help_line(content, "Space", "Jump")
	_add_help_line(content, "Shift", "Run")
	_add_help_line(content, "Alt", "Crouch")
	_add_help_line(content, "Mouse / Left Click", "Aim & Shoot (3D Mode)")
	_add_help_line(content, "1, 2, 3, 4 / Scroll", "Switch Weapon (Pistol/Rifle/Shotgun/C4)")
	_add_help_line(content, "G / Right Click", "Throw / Detonate GTA 5 Sticky Bomb")
	_add_help_line(content, "F", "Grapple Hook (2D Mode)")
	_add_help_line(content, "Ctrl+WASD", "Steer Grapple Reticle")
	_add_help_line(content, "E", "Release Grapple")
	
	var spacer2 := Control.new()
	spacer2.custom_minimum_size = Vector2(0, 15)
	content.add_child(spacer2)
	
	# P2 Section
	var p2_title := Label.new()
	p2_title.text = "PLAYER 2 — BLUE ASSASSIN"
	p2_title.add_theme_font_size_override("font_size", 22)
	p2_title.add_theme_color_override("font_color", Color(0.2, 0.4, 0.95))
	content.add_child(p2_title)
	
	_add_help_line(content, "Arrow Keys", "Move")
	_add_help_line(content, "RCtrl", "Jump / Drop from Ceiling")
	_add_help_line(content, "RShift", "Run")
	_add_help_line(content, "Tab", "Crouch")
	_add_help_line(content, "Mouse / Left Click", "Aim & Shoot (2D Mode)")
	
	var spacer3 := Control.new()
	spacer3.custom_minimum_size = Vector2(0, 15)
	content.add_child(spacer3)
	
	# General Controls
	var gen_title := Label.new()
	gen_title.text = "GENERAL"
	gen_title.add_theme_font_size_override("font_size", 22)
	gen_title.add_theme_color_override("font_color", Color(0.7, 0.7, 0.8))
	content.add_child(gen_title)
	
	_add_help_line(content, "Shift + ?", "Toggle This Help")
	_add_help_line(content, "Ctrl + R", "Restart Game")
	_add_help_line(content, "V", "Switch Camera (Red ↔ Blue)")
	
	var spacer4 := Control.new()
	spacer4.custom_minimum_size = Vector2(0, 10)
	content.add_child(spacer4)
	
	# Close hint
	var close_hint := Label.new()
	close_hint.text = "Press Shift + ? again to close"
	close_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	close_hint.add_theme_font_size_override("font_size", 16)
	close_hint.add_theme_color_override("font_color", Color(0.5, 0.5, 0.6))
	content.add_child(close_hint)
	
	return panel


func _add_help_line(parent: VBoxContainer, key: String, action: String) -> void:
	var hbox := HBoxContainer.new()
	hbox.add_theme_constant_override("separation", 20)
	parent.add_child(hbox)
	
	var key_label := Label.new()
	key_label.text = key
	key_label.custom_minimum_size = Vector2(220, 0)
	key_label.add_theme_font_size_override("font_size", 18)
	key_label.add_theme_color_override("font_color", Color(1.0, 0.95, 0.7))
	hbox.add_child(key_label)
	
	var action_label := Label.new()
	action_label.text = action
	action_label.add_theme_font_size_override("font_size", 18)
	action_label.add_theme_color_override("font_color", Color(0.85, 0.85, 0.9))
	hbox.add_child(action_label)


func _spawn_bomb_networked(spawn_pos: Vector3, vel: Vector3, ang: Vector3, pid: int) -> void:
	var bomb := RigidBody3D.new()
	bomb.contact_monitor = true
	bomb.max_contacts_reported = 4

	var cs   := CollisionShape3D.new()
	var bshp := BoxShape3D.new()
	bshp.size = Vector3(0.2, 0.12, 0.3)
	cs.shape = bshp
	bomb.add_child(cs)

	var mi   := MeshInstance3D.new()
	var bm   := BoxMesh.new()
	bm.size  = Vector3(0.2, 0.12, 0.3)
	var bmat := StandardMaterial3D.new()
	bmat.albedo_color = Color(0.2, 0.22, 0.25)
	bmat.roughness    = 0.7
	bm.material = bmat
	mi.mesh = bm
	bomb.add_child(mi)

	var strip := MeshInstance3D.new()
	var sm    := BoxMesh.new()
	sm.size   = Vector3(0.21, 0.03, 0.1)
	var smat  := StandardMaterial3D.new()
	smat.albedo_color          = Color(0.95, 0.15, 0.1)
	smat.emission_enabled      = true
	smat.emission              = Color(0.95, 0.15, 0.1)
	smat.emission_energy_multiplier = 1.5
	sm.material  = smat
	strip.position = Vector3(0, 0.05, 0)
	bomb.add_child(strip)

	var led := OmniLight3D.new()
	led.name          = "LEDLight"
	led.light_color   = Color(1.0, 0.1, 0.1)
	led.light_energy  = 3.0
	led.omni_range    = 2.5
	bomb.add_child(led)

	bomb.set_script(preload("res://Scripts/Bomb.gd"))
	bomb.set_process(true)
	bomb.set("owner_id", pid)

	add_child(bomb)
	bomb.global_position  = spawn_pos
	bomb.linear_velocity  = vel
	bomb.angular_velocity = ang


func _setup_ai() -> void:
	var ai_script := load("res://Scripts/AIController.gd") as GDScript
	if not ai_script:
		return
	ai_controller = Node.new()
	ai_controller.name = "AIController"
	ai_controller.set_script(ai_script)
	ai_controller.set("ai_player_id", GameManager.ai_plays_as)
	ai_controller.set("ai_difficulty", GameManager.ai_difficulty)
	add_child(ai_controller)

	var ai_3d := p2_3d if GameManager.ai_plays_as == 2 else p1_3d
	var ai_2d := p2_2d if GameManager.ai_plays_as == 2 else p1_2d
	var enemy_3d := p1_3d if GameManager.ai_plays_as == 2 else p2_3d
	var enemy_2d := p1_2d if GameManager.ai_plays_as == 2 else p2_2d

	if ai_3d: ai_3d.set("ai_controller", ai_controller)
	if ai_2d: ai_2d.set("ai_controller", ai_controller)

	ai_controller.call("setup", ai_3d, ai_2d, enemy_3d, enemy_2d)
