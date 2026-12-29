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
const P1_2D_SPAWN := Vector2(-256, 256)   # shadow of P1_3D_SPAWN (-8, 8) at 32 px/m
const P2_2D_SPAWN := Vector2(256, -256)   # shadow of P2_3D_SPAWN (8, -8) at 32 px/m

var menu_instance: Node = null

func _ready() -> void:
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	menu_instance = (load("res://Scripts/MainMenu.gd") as GDScript).new()
	add_child(menu_instance)
	menu_instance.play_requested.connect(_start_game)
	
	if "--test-visuals" in OS.get_cmdline_user_args() or "--test-visuals" in OS.get_cmdline_args():
		_run_visual_test_sequence()

	if "--aegis-smoke" in OS.get_cmdline_user_args() or "--aegis-smoke" in OS.get_cmdline_args():
		_run_aegis_smoke()

	if "--ai-probe" in OS.get_cmdline_user_args() or "--ai-probe" in OS.get_cmdline_args():
		_run_ai_probe()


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


func _run_aegis_smoke() -> void:
	await get_tree().create_timer(0.2).timeout
	_start_game()
	await get_tree().create_timer(0.4).timeout
	# Keep the arena in State A (3D) for the whole test: the automatic
	# dimension-swap timer would otherwise fire mid-run and flip the view to 2D.
	if GameManager.timer:
		GameManager.timer.stop()
	var wt = GameManager.get("_warning_timer")
	if wt:
		wt.stop()
	var cam = env_3d.get_node_or_null("Camera3D")
	_slog(str("[SMOKE] cam=") + str(cam != null) + str(" script=") + str((cam.get_script().resource_path if cam and cam.get_script() else "none")))
	_slog(str("[SMOKE] cam_target=") + str((cam.get("target") if cam else null)) + str(" fov=") + str((cam.fov if cam else 0.0)) + str(" pos=") + str((cam.global_position if cam else Vector3.ZERO)))
	_slog(str("[SMOKE] p1=") + str(p1_3d) + str(" iron=") + str((p1_3d.get("_is_iron_man") if p1_3d else null)) + str(" suit=") + str((p1_3d.get("_suit") if p1_3d else null)))
	_slog(str("[SMOKE] p2_iron=") + str((p2_3d.get("_is_iron_man") if p2_3d else null)))
	var p2_suit = p2_3d.get("_suit") if p2_3d else null
	_slog(str("[SMOKE] p2_suit=") + str(p2_suit) + str(" palette=") + str((p2_suit.get("palette") if p2_suit else -1)) + str(" armor=") + str((p2_suit.get("mat_red").albedo_color if p2_suit and p2_suit.get("mat_red") else Color.BLACK)))
	if DisplayServer.get_name() != "headless" and cam:
		await get_tree().create_timer(0.4).timeout
		await _smoke_shot("aegis_smoke_1_ground")
		cam.set("_yaw", PI + 0.38)
		cam.set("_pitch", -0.06)
		await get_tree().create_timer(0.5).timeout
		await _smoke_shot("aegis_smoke_2_front")
		cam.set("_yaw", 0.0)
		cam.set("_pitch", -0.22)
		await get_tree().create_timer(0.4).timeout
	if p1_3d and p1_3d.has_method("aegis_flight_state"):
		var st0: Dictionary = p1_3d.call("aegis_flight_state")
		_slog(str("[SMOKE] state0=") + str(st0))
		p1_3d.call("_set_flying", true, true)
		await get_tree().create_timer(0.7).timeout
		if DisplayServer.get_name() != "headless" and cam:
			await _smoke_shot("aegis_smoke_3_flight")
			cam.set("_yaw", PI - 0.45)
			cam.set("_pitch", -0.12)
			await get_tree().create_timer(0.45).timeout
			await _smoke_shot("aegis_smoke_4_flight_front")
		var st1: Dictionary = p1_3d.call("aegis_flight_state")
		_slog(str("[SMOKE] after_launch pos=") + str(p1_3d.global_position) + str(" state=") + str(st1))
		_slog(str("[SMOKE] cam_air pos=") + str((cam.global_position if cam else Vector3.ZERO)) + str(" fov=") + str((cam.fov if cam else 0.0)) + str(" rot=") + str((cam.rotation if cam else Vector3.ZERO)))
		var rig = p1_3d.get("_skeleton").get("rig") if p1_3d.get("_skeleton") else null
		if rig:
			var joints: Dictionary = p1_3d.get("_skeleton").get("joints")
			_slog(str("[SMOKE] rig_children=") + str(rig.get_child_count()) + str(" joints=") + str(joints.size()) + str(" visible=") + str(rig.visible))
	# ── Shooting / recoil / P2 clone-plant regression ────────────────────────
	if p1_3d and p2_3d and cam:
		p1_3d.call("reset_state", P1_3D_SPAWN)
		p2_3d.call("reset_state", P2_3D_SPAWN)
		p2_3d.global_position = Vector3(P1_3D_SPAWN.x, 0.9, P1_3D_SPAWN.z - 4.0)
		p2_3d.velocity = Vector3.ZERO
		await get_tree().create_timer(0.3).timeout
		# Converge the camera forward (crosshair) onto Blue's chest.
		var chest: Vector3 = p2_3d.global_position + Vector3.UP * 1.1
		for _k in range(5):
			var cpos: Vector3 = cam.global_position
			var dvec: Vector3 = chest - cpos
			cam.set("_yaw", atan2(-dvec.x, -dvec.z))
			cam.set("_pitch", clampf(atan2(dvec.y, Vector2(dvec.x, dvec.z).length()), -1.43, 1.43))
			await get_tree().create_timer(0.2).timeout
		var cpos2: Vector3 = cam.global_position
		var fwd_err: float = rad_to_deg((-cam.global_transform.basis.z).angle_to((chest - cpos2).normalized()))
		_slog(str("[SMOKE] aim_err_deg=") + str(fwd_err) + str(" cam_yaw=") + str(cam.call("get_yaw")) + str(" pitch=") + str(cam.get("_pitch")) + str(" cam_pos=") + str(cpos2))
		var wpn = p1_3d.get("_weapon")
		if wpn:
			for w in [0, 1]:
				GameManager._health[2] = 100.0
				GameManager.health_changed.emit(2, 100.0, GameManager.max_health)
				wpn.call("set_weapon", w)
				await get_tree().create_timer(0.4).timeout
				var rot_before: float = cam.rotation.x
				wpn.call("try_fire")
				await get_tree().create_timer(0.05).timeout
				_slog(str("[SMOKE] shoot wpn=") + str(w) + str(" rot_x=") + str(rot_before) + str("->") + str(cam.rotation.x) + str(" recoil=") + str(cam.get("_recoil")) + str(" pitch=") + str(cam.get("_pitch")) + str(" hp2=") + str(GameManager.get_health(2)))
			await get_tree().create_timer(0.9).timeout
			_slog(str("[SMOKE] recoil_settled=") + str(cam.get("_recoil")) + str(" rot_x=") + str(cam.rotation.x) + str(" pitch=") + str(cam.get("_pitch")))
			wpn.call("do_melee", p1_3d.call("_rig"))
			await get_tree().create_timer(0.3).timeout
			_slog(str("[SMOKE] melee_ok hp2=") + str(GameManager.get_health(2)))
			GameManager._health[2] = 100.0
			GameManager.health_changed.emit(2, 100.0, GameManager.max_health)
		# ── AEGIS attacking arsenal (P1) + shield kit (P2) — every weapon ────
		var wpn2 = p1_3d.get("_weapon")
		var shd = p2_3d.get("_shield")
		if wpn2:
			_slog(str("[SMOKE] arsenal=") + str((wpn2.get_script().resource_path if wpn2.get_script() else "none")) + str(" set_controls=") + str(wpn2.has_method("set_controls")) + str(" shield=") + str(shd != null) + str(" shield_group=") + str(get_tree().get_nodes_in_group("aegis_shield_3d").size()))
			# Drive the arsenal directly (bypass Player3D's live mouse/keyboard polling).
			wpn2.set("manual_controls", true)
			p1_3d.call("reset_state", P1_3D_SPAWN)
			p2_3d.call("reset_state", P2_3D_SPAWN)
			p2_3d.global_position = Vector3(P1_3D_SPAWN.x, 0.9, P1_3D_SPAWN.z - 3.0)
			p2_3d.velocity = Vector3.ZERO
			await get_tree().create_timer(0.3).timeout
			for _k in range(5):
				var cp2: Vector3 = cam.global_position
				var dv2: Vector3 = (p2_3d.global_position + Vector3.UP * 1.1) - cp2
				cam.set("_yaw", atan2(-dv2.x, -dv2.z))
				cam.set("_pitch", clampf(atan2(dv2.y, Vector2(dv2.x, dv2.z).length()), -1.43, 1.43))
				await get_tree().create_timer(0.18).timeout
			# 1) Palm Repulsor (LMB hold)
			GameManager._health[2] = 100.0
			wpn2.call("clear_all")
			wpn2.call("set_controls", true, false, false, "")
			await get_tree().create_timer(0.26).timeout
			wpn2.call("clear_controls")
			var d_pulse: float = 100.0 - GameManager.get_health(2)
			# 2) Twin Repulsor Beam (RMB hold)
			GameManager._health[2] = 100.0
			wpn2.call("clear_all")
			wpn2.call("set_controls", false, true, false, "")
			await get_tree().create_timer(0.4).timeout
			wpn2.call("clear_controls")
			var d_beam: float = 100.0 - GameManager.get_health(2)
			# 3) Core Burst (1)
			GameManager._health[2] = 100.0
			wpn2.call("clear_all")
			wpn2.call("_try_special", "chest", "CORE BURST")
			await get_tree().create_timer(1.25).timeout
			var d_chest: float = 100.0 - GameManager.get_health(2)
			# 4) Shoulder Salvo (2)
			GameManager._health[2] = 100.0
			wpn2.call("clear_all")
			wpn2.call("_try_special", "salvo", "SHOULDER SALVO")
			await get_tree().create_timer(2.3).timeout
			var d_salvo: float = 100.0 - GameManager.get_health(2)
			# 5) Fire Jets (3 hold)
			GameManager._health[2] = 100.0
			wpn2.call("clear_all")
			wpn2.call("set_controls", false, false, true, "")
			await get_tree().create_timer(0.42).timeout
			wpn2.call("clear_controls")
			await get_tree().create_timer(0.1).timeout
			var d_flame: float = 100.0 - GameManager.get_health(2)
			# 6) Solar Sweep (4)
			GameManager._health[2] = 100.0
			wpn2.call("clear_all")
			wpn2.call("_try_special", "sweep", "SOLAR SWEEP")
			await get_tree().create_timer(1.75).timeout
			var d_sweep: float = 100.0 - GameManager.get_health(2)
			# 7) Shock Wave (Q)
			GameManager._health[2] = 100.0
			wpn2.call("clear_all")
			wpn2.call("set_controls", false, false, false, "shock")
			await get_tree().create_timer(0.12).timeout
			var d_shock: float = 100.0 - GameManager.get_health(2)
			# 8) Fracture (X)
			GameManager._health[2] = 100.0
			wpn2.call("clear_all")
			wpn2.call("_try_special", "fracture", "FRACTURE")
			await get_tree().create_timer(0.8).timeout
			var d_fract: float = 100.0 - GameManager.get_health(2)
			_slog(str("[SMOKE] arsenal dmg pulse=") + str(d_pulse) + str(" beam=") + str(d_beam) + str(" chest=") + str(d_chest) + str(" salvo=") + str(d_salvo) + str(" flame=") + str(d_flame) + str(" sweep=") + str(d_sweep) + str(" shock=") + str(d_shock) + str(" fracture=") + str(d_fract))
			# 9) Melee combo (F) — move Blue to arm's reach.
			p2_3d.global_position = Vector3(P1_3D_SPAWN.x, 0.9, P1_3D_SPAWN.z - 1.6)
			await get_tree().create_timer(0.25).timeout
			GameManager._health[2] = 100.0
			wpn2.call("clear_all")
			wpn2.call("do_melee", p1_3d.call("_rig"))
			await get_tree().create_timer(0.45).timeout
			var d_melee: float = 100.0 - GameManager.get_health(2)
			# 10) Dive Slam (E while flying)
			p2_3d.global_position = Vector3(P1_3D_SPAWN.x + 1.2, 0.9, P1_3D_SPAWN.z - 0.6)
			GameManager._health[2] = 100.0
			wpn2.call("clear_all")
			p1_3d.call("_set_flying", true, true)
			await get_tree().create_timer(0.25).timeout
			wpn2.call("set_controls", false, false, false, "slam")
			var waited: float = 0.0
			while waited < 2.0 and bool(wpn2.get("slam_diving")):
				await get_tree().create_timer(0.1).timeout
				waited += 0.1
			await get_tree().create_timer(0.15).timeout
			var d_slam: float = 100.0 - GameManager.get_health(2)
			p1_3d.call("_set_flying", false)
			_slog(str("[SMOKE] arsenal dmg melee=") + str(d_melee) + str(" dive_slam=") + str(d_slam) + str(" (waited ") + str(waited) + str("s)"))
			wpn2.set("manual_controls", false)
			p1_3d.call("reset_state", P1_3D_SPAWN)
			p2_3d.call("reset_state", P2_3D_SPAWN)
		if shd:
			# ── P2 shield kit: Guard, Perfect Guard parry, Aegis Field, Evade ────
			shd.set("manual_controls", true)
			shd.call("reset_state")
			p2_3d.global_position = Vector3(P1_3D_SPAWN.x, 0.9, P1_3D_SPAWN.z - 2.6)
			p2_3d.velocity = Vector3.ZERO
			await get_tree().create_timer(0.3).timeout
			GameManager._health[2] = 100.0
			shd.call("set_guard", true)
			await get_tree().create_timer(0.25).timeout
			GameManager.apply_damage(2, 50.0, p1_3d.global_position, "test")
			var g_guard: float = 100.0 - GameManager.get_health(2)
			shd.call("set_guard", false)
			await get_tree().create_timer(0.12).timeout
			GameManager._health[2] = 100.0
			GameManager._health[1] = 100.0
			shd.call("set_guard", true)
			GameManager.apply_damage(2, 50.0, p1_3d.global_position, "test")
			var g_parry: float = 100.0 - GameManager.get_health(2)
			var g_riposte: float = 100.0 - GameManager.get_health(1)
			shd.call("set_guard", false)
			await get_tree().create_timer(0.7).timeout
			shd.call("try_field")
			var absorbed: int = 0
			var leak: float = 0.0
			for _i in range(4):
				GameManager._health[2] = 100.0
				GameManager.apply_damage(2, 30.0, p1_3d.global_position, "test")
				var took: float = 100.0 - GameManager.get_health(2)
				if took <= 0.01:
					absorbed += 1
				else:
					leak = took
				await get_tree().create_timer(0.22).timeout
			await get_tree().create_timer(0.6).timeout
			shd.call("reset_state")
			GameManager._health[2] = 100.0
			shd.call("try_dodge", false)
			GameManager.apply_damage(2, 40.0, p1_3d.global_position, "test")
			var g_dodge: float = 100.0 - GameManager.get_health(2)
			await get_tree().create_timer(0.8).timeout
			_slog(str("[SMOKE] shield guard=") + str(g_guard) + str(" (expect 9) parry=") + str(g_parry) + str(" (0) riposte=") + str(g_riposte) + str(" (20) field_absorbed=") + str(absorbed) + str("/3 leak=") + str(leak) + str(" dodge_iframe=") + str(g_dodge) + str(" state=") + str(shd.call("aegis_state")))
			shd.set("manual_controls", false)
			GameManager._health[1] = 100.0
			GameManager._health[2] = 100.0
			p1_3d.call("reset_state", P1_3D_SPAWN)
			p2_3d.call("reset_state", P2_3D_SPAWN)
			# Posed screenshots: Aegis Field + Core Burst beam, then Guard + Salvo.
			if DisplayServer.get_name() != "headless":
				p2_3d.global_position = Vector3(P1_3D_SPAWN.x, 0.9, P1_3D_SPAWN.z - 3.4)
				await get_tree().create_timer(0.35).timeout
				for _k in range(4):
					var cp3: Vector3 = cam.global_position
					var dv3: Vector3 = (p2_3d.global_position + Vector3.UP * 1.1) - cp3
					cam.set("_yaw", atan2(-dv3.x, -dv3.z))
					cam.set("_pitch", clampf(atan2(dv3.y, Vector2(dv3.x, dv3.z).length()), -1.43, 1.43))
					await get_tree().create_timer(0.15).timeout
				_slog("[SMOKE] pose A: field + chest")
				shd.call("try_field")
				wpn2.call("clear_all")
				wpn2.call("_try_special", "chest", "CORE BURST")
				await get_tree().create_timer(0.68).timeout
				await _smoke_shot("aegis_smoke_6_aegis_beam")
				await get_tree().create_timer(0.9).timeout
				shd.set("manual_controls", true)
				shd.call("reset_state")
				shd.call("set_guard", true)
				wpn2.call("clear_all")
				wpn2.call("_try_special", "salvo", "SHOULDER SALVO")
				await get_tree().create_timer(0.52).timeout
				await _smoke_shot("aegis_smoke_7_guard_salvo")
				shd.call("set_guard", false)
				shd.set("manual_controls", false)
				await get_tree().create_timer(0.4).timeout
				p1_3d.call("reset_state", P1_3D_SPAWN)
				p2_3d.call("reset_state", P2_3D_SPAWN)
				# Blue Iron Man close-up: P2's 3D armour, no shield in the way.
				p2_3d.global_position = Vector3(P1_3D_SPAWN.x + 1.15, 0.9, P1_3D_SPAWN.z - 2.75)
				p2_3d.velocity = Vector3.ZERO
				await get_tree().create_timer(0.3).timeout
				for _k in range(4):
					var cp4: Vector3 = cam.global_position
					var dv4: Vector3 = (p2_3d.global_position + Vector3.UP * 1.15) - cp4
					cam.set("_yaw", atan2(-dv4.x, -dv4.z))
					cam.set("_pitch", clampf(atan2(dv4.y, Vector2(dv4.x, dv4.z).length()), -1.43, 1.43))
					await get_tree().create_timer(0.15).timeout
				await _smoke_shot("aegis_smoke_8_blue_iron_man")
				p2_3d.call("reset_state", P2_3D_SPAWN)
		# P2 clone planting through the crosshair path (bird's-eye preset is gone).
		if p2_3d.has_method("_implant_clone_at"):
			p2_3d.call("_implant_clone_at", Vector3(-11.0, 0.9, -11.0))
			await get_tree().create_timer(0.25).timeout
			var clones: Array = []
			for c in get_tree().get_nodes_in_group("p2_body_3d"):
				if c != p2_3d and bool(c.get("is_idle_clone")):
					clones.append(c)
			_slog(str("[SMOKE] clones_planted=") + str(clones.size()))
			for c in clones:
				c.queue_free()
		# ── Ant-Man Pym powers (P2 in 3D): shrink / giant / punch / stomp ────
		var ant = p2_3d.get("_ant")
		if ant:
			ant.set("manual_controls", true)
			ant.call("reset_state")
			p1_3d.call("reset_state", P1_3D_SPAWN)
			p2_3d.call("reset_state", P2_3D_SPAWN)
			p2_3d.global_position = Vector3(P1_3D_SPAWN.x, 0.05, P1_3D_SPAWN.z - 1.5)
			p2_3d.velocity = Vector3.ZERO
			await get_tree().create_timer(0.35).timeout
			var face_d: Vector3 = p1_3d.global_position - p2_3d.global_position
			p2_3d.call("_sync_visual_yaw", atan2(-face_d.x, -face_d.z))
			await get_tree().create_timer(0.1).timeout
			# 1) SHRINK: 0.24x, capsule shrinks, takes 42% damage, 6 dmg ant sting.
			GameManager._health[1] = 100.0
			GameManager._health[2] = 100.0
			ant.call("toggle_shrink")
			await get_tree().create_timer(0.7).timeout
			var a_tiny: Dictionary = ant.call("ant_state")
			GameManager.apply_damage(2, 40.0, p1_3d.global_position, "test")
			var dmg_tiny: float = 100.0 - GameManager.get_health(2)
			GameManager._health[2] = 100.0
			p2_3d.call("_sync_visual_yaw", atan2(-face_d.x, -face_d.z))
			ant.call("try_punch")
			await get_tree().create_timer(0.1).timeout
			var dmg_p_tiny: float = 100.0 - GameManager.get_health(1)
			await get_tree().create_timer(0.6).timeout
			# 2) GIANT: 2.7x, capsule grows, takes 62% damage, 32 dmg punch + 34 dmg stomp.
			GameManager._health[1] = 100.0
			ant.call("toggle_giant")
			await get_tree().create_timer(0.95).timeout
			var a_giant: Dictionary = ant.call("ant_state")
			GameManager.apply_damage(2, 40.0, p1_3d.global_position, "test")
			var dmg_giant: float = 100.0 - GameManager.get_health(2)
			GameManager._health[2] = 100.0
			GameManager._health[1] = 100.0
			var p1_before: Vector3 = p1_3d.global_position
			p2_3d.call("_sync_visual_yaw", atan2(-face_d.x, -face_d.z))
			ant.call("try_punch")
			await get_tree().create_timer(0.35).timeout
			var dmg_p_giant: float = 100.0 - GameManager.get_health(1)
			var kb_giant: float = p1_3d.global_position.distance_to(p1_before)
			GameManager._health[1] = 100.0
			await get_tree().create_timer(0.7).timeout
			p1_3d.global_position = p2_3d.global_position + Vector3(0.0, 0.05, -3.0)
			p1_3d.velocity = Vector3.ZERO
			await get_tree().create_timer(0.25).timeout
			var p1_before2: Vector3 = p1_3d.global_position
			var st_ok: bool = bool(ant.call("try_stomp"))
			await get_tree().create_timer(0.3).timeout
			var dmg_stomp: float = 100.0 - GameManager.get_health(1)
			var kb_stomp: float = p1_3d.global_position.distance_to(p1_before2)
			var st_again: bool = bool(ant.call("try_stomp"))
			await get_tree().create_timer(0.35).timeout
			# 3) Back to normal size.
			ant.call("toggle_giant")
			await get_tree().create_timer(0.75).timeout
			var a_norm: Dictionary = ant.call("ant_state")
			_slog(str("[SMOKE] antman tiny=") + str(a_tiny) + str(" in_tiny_dmg=") + str(dmg_tiny) + str(" (16.8) tiny_punch=") + str(dmg_p_tiny) + str(" (6)"))
			_slog(str("[SMOKE] antman giant=") + str(a_giant) + str(" in_giant_dmg=") + str(dmg_giant) + str(" (24.8) giant_punch=") + str(dmg_p_giant) + str(" (32) kb=") + str(snappedf(kb_giant, 0.01)))
			_slog(str("[SMOKE] antman stomp_ok=") + str(st_ok) + str(" dmg=") + str(dmg_stomp) + str(" (34) kb=") + str(snappedf(kb_stomp, 0.01)) + str(" cd_blocks=") + str(not st_again) + str(" normal=") + str(a_norm.get("size")) + str("/") + str(snappedf(float(a_norm.get("scale", 0.0)), 0.01)))
			if DisplayServer.get_name() != "headless" and cam:
				# Posed shots: Blue tiny beside Red, then giant.
				p1_3d.call("reset_state", P1_3D_SPAWN)
				p2_3d.call("reset_state", P2_3D_SPAWN)
				p2_3d.global_position = Vector3(P1_3D_SPAWN.x + 1.0, 0.05, P1_3D_SPAWN.z - 2.6)
				p2_3d.velocity = Vector3.ZERO
				ant.call("toggle_shrink")
				await get_tree().create_timer(0.85).timeout
				for _k in range(4):
					var cp5: Vector3 = cam.global_position
					var dv5: Vector3 = (p2_3d.global_position + Vector3.UP * 0.22) - cp5
					cam.set("_yaw", atan2(-dv5.x, -dv5.z))
					cam.set("_pitch", clampf(atan2(dv5.y, Vector2(dv5.x, dv5.z).length()), -1.43, 1.43))
					await get_tree().create_timer(0.15).timeout
				await _smoke_shot("aegis_smoke_9_ant_tiny")
				ant.call("toggle_shrink")
				await get_tree().create_timer(0.6).timeout
				ant.call("toggle_giant")
				p2_3d.global_position = Vector3(P1_3D_SPAWN.x + 1.16, 0.05, P1_3D_SPAWN.z - 4.2)
				p2_3d.velocity = Vector3.ZERO
				await get_tree().create_timer(1.0).timeout
				for _k in range(4):
					var cp6: Vector3 = cam.global_position
					var dv6: Vector3 = (p2_3d.global_position + Vector3.UP * 1.7) - cp6
					cam.set("_yaw", atan2(-dv6.x, -dv6.z))
					cam.set("_pitch", clampf(atan2(dv6.y, Vector2(dv6.x, dv6.z).length()), -1.43, 1.43))
					await get_tree().create_timer(0.15).timeout
				await _smoke_shot("aegis_smoke_10_ant_giant")
			# Camera follow: the AEGIS shoulder rig must track Blue's body height.
			if cam:
				ant.call("reset_state")
				cam.set("target", p2_3d)
				ant.call("toggle_shrink")
				await get_tree().create_timer(1.1).timeout
				var eh_tiny: float = float(p2_3d.call("body_eye_height"))
				var cy_tiny: float = cam.global_position.y - p2_3d.global_position.y
				var cd_tiny: float = Vector2(cam.global_position.x - p2_3d.global_position.x, cam.global_position.z - p2_3d.global_position.z).length()
				ant.call("toggle_giant")
				await get_tree().create_timer(1.25).timeout
				var eh_giant: float = float(p2_3d.call("body_eye_height"))
				var cy_giant: float = cam.global_position.y - p2_3d.global_position.y
				var cd_giant: float = Vector2(cam.global_position.x - p2_3d.global_position.x, cam.global_position.z - p2_3d.global_position.z).length()
				ant.call("toggle_giant")
				await get_tree().create_timer(0.3).timeout
				cam.set("target", p1_3d)
				_slog(str("[SMOKE] cam_ant follow eh_tiny=") + str(snappedf(eh_tiny, 0.01)) + str(" cam_y=") + str(snappedf(cy_tiny, 0.01)) + str(" dist=") + str(snappedf(cd_tiny, 0.01)) + str(" | eh_giant=") + str(snappedf(eh_giant, 0.01)) + str(" cam_y=") + str(snappedf(cy_giant, 0.01)) + str(" dist=") + str(snappedf(cd_giant, 0.01)) + str(" | delta_y=") + str(snappedf(cy_giant - cy_tiny, 0.01)) + str(" (expect ~3.30)"))
			ant.call("reset_state")
			ant.set("manual_controls", false)
			GameManager._health[1] = 100.0
			GameManager._health[2] = 100.0
			p1_3d.call("reset_state", P1_3D_SPAWN)
			p2_3d.call("reset_state", P2_3D_SPAWN)
		await get_tree().create_timer(0.1).timeout
		p1_3d.call("reset_state", P1_3D_SPAWN)
		p2_3d.call("reset_state", P2_3D_SPAWN)

	# Dimension swap round-trip (2D <-> 3D) must keep the camera + suit alive.
	GameManager.is_3d_mode = false
	GameManager.mode_changed.emit(false)
	await get_tree().create_timer(0.35).timeout
	_slog(str("[SMOKE] swapped_to_2d cam_valid=") + str((cam != null and is_instance_valid(cam))) + str(" fov=") + str((cam.fov if cam else 0.0)))
	_slog(str("[SMOKE] 2d p1=") + str((p1_2d.global_position if p1_2d else Vector2.ZERO)) + str(" p2=") + str((p2_2d.global_position if p2_2d else Vector2.ZERO)) + str(" <- 3d p1=") + str((p1_3d.global_position if p1_3d else Vector3.ZERO)) + str(" p2=") + str((p2_3d.global_position if p2_3d else Vector3.ZERO)))
	# 2D shadow-arena check: same walls/bounds as 3D, graph builds cleanly.
	if p1_2d and p2_2d:
		_slog(str("[SMOKE] 2d_spawns p1=") + str(P1_2D_SPAWN) + str(" p2=") + str(P2_2D_SPAWN) + str(" (3d shadows: ") + str(Vector2(P1_3D_SPAWN.x, P1_3D_SPAWN.z) * 32.0) + str(" / ") + str(Vector2(P2_3D_SPAWN.x, P2_3D_SPAWN.z) * 32.0) + str(")"))
		var g2 = (load("res://Scripts/TacticalGraph2D.gd") as GDScript).new()
		g2.call("build_graph", p2_2d.get_world_2d().direct_space_state)
		var ids2: Array = g2.call("get_all_node_ids")
		var node_floor: int = g2.call("get_nearest_node_id", Vector2(-255.0, 354.0))
		var node_shelf: int = g2.call("get_nearest_node_id", Vector2(-240.0, -174.0))
		var node_top_c: int = g2.call("get_nearest_node_id", Vector2(240.0, 82.0))
		var pth_floor: Array = g2.call("get_path_positions", P1_2D_SPAWN, node_floor)
		var pth_shelf: Array = g2.call("get_path_positions", P1_2D_SPAWN, node_shelf)
		var pth_c: Array = g2.call("get_path_positions", P1_2D_SPAWN, node_top_c)
		_slog(str("[SMOKE] graph2d nodes=") + str(ids2.size()) + str(" floor_path=") + str(pth_floor.size()) + str(" shelf_path=") + str(pth_shelf.size()) + str(" wallC_path=") + str(pth_c.size()))
		# 2D roles: Blue (P2) wields the AEGIS 2D attack kit, Red (P1) grapples.
		var wpn2d = p2_2d.get("_weapon")
		_slog(str("[SMOKE] 2d_roles armed1=") + str(GameManager.is_armed(1)) + str(" armed2=") + str(GameManager.is_armed(2)) + str(" p1_cable=") + str(p1_2d.get("_cable") != null) + str(" p2_weapon2d=") + str(wpn2d != null))
		if wpn2d:
			wpn2d.set("manual_controls", true)
			p1_2d.call("reset_state", P1_2D_SPAWN)
			p2_2d.call("reset_state", P2_2D_SPAWN)
			_smoke_place_2d(-150.0, 150.0)
			wpn2d.set("manual_aim", Vector2(150.0, 324.0))
			await get_tree().create_timer(0.25).timeout
			# 1) Palm Repulsor x3 -> 12 + 12 + twin 24
			_smoke_heal()
			for _i in range(3):
				wpn2d.call("_fire_pulse")
				await get_tree().create_timer(0.06).timeout
			var d_p: float = 100.0 - GameManager.get_health(1)
			# 2) Twin Repulsor Beam (hold)
			_smoke_heal()
			wpn2d.call("set_controls", false, true, false, "")
			await get_tree().create_timer(0.32).timeout
			wpn2d.call("set_controls", false, false, false, "")
			var d_b: float = 100.0 - GameManager.get_health(1)
			# 3) Core Burst
			_smoke_heal()
			wpn2d.call("_try_special", "chest", "CORE BURST")
			await get_tree().create_timer(1.25).timeout
			var d_c: float = 100.0 - GameManager.get_health(1)
			# 4) Shoulder Salvo
			_smoke_heal()
			wpn2d.call("_try_special", "salvo", "SHOULDER SALVO")
			await get_tree().create_timer(1.5).timeout
			var d_s: float = 100.0 - GameManager.get_health(1)
			# 5) Fire Jets
			_smoke_heal()
			wpn2d.call("set_controls", false, false, true, "")
			await get_tree().create_timer(0.5).timeout
			wpn2d.call("set_controls", false, false, false, "")
			await get_tree().create_timer(0.3).timeout
			var d_j: float = 100.0 - GameManager.get_health(1)
			# 6) Solar Sweep
			_smoke_heal()
			_smoke_place_2d(-150.0, 150.0)
			wpn2d.call("_try_special", "sweep", "SOLAR SWEEP")
			await get_tree().create_timer(1.7).timeout
			var d_w: float = 100.0 - GameManager.get_health(1)
			# 7) Shock Wave
			_smoke_heal()
			_smoke_place_2d(-150.0, 0.0)
			await get_tree().create_timer(0.1).timeout
			wpn2d.call("_try_special", "shock", "SHOCK WAVE")
			await get_tree().create_timer(0.15).timeout
			var d_k: float = 100.0 - GameManager.get_health(1)
			# 8) Fracture
			_smoke_heal()
			_smoke_place_2d(-150.0, 150.0)
			await get_tree().create_timer(0.1).timeout
			wpn2d.call("_try_special", "fracture", "FRACTURE")
			await get_tree().create_timer(0.65).timeout
			var d_f: float = 100.0 - GameManager.get_health(1)
			# 9) Melee (jab)
			_smoke_heal()
			_smoke_place_2d(-150.0, -80.0)
			await get_tree().create_timer(0.15).timeout
			wpn2d.call("do_melee")
			await get_tree().create_timer(0.3).timeout
			var d_m: float = 100.0 - GameManager.get_health(1)
			# 10) C4 throw + detonate
			_smoke_heal()
			_smoke_place_2d(-150.0, 110.0)
			await get_tree().create_timer(0.15).timeout
			wpn2d.call("_try_special", "bomb", "C4")
			await get_tree().create_timer(0.5).timeout
			wpn2d.call("_try_special", "detonate", "DETONATE")
			await get_tree().create_timer(0.2).timeout
			var d_o: float = 100.0 - GameManager.get_health(1)
			_slog(str("[SMOKE] 2d aegis dmg pulse3=") + str(d_p) + str(" (expect 48) beam=") + str(d_b) + str(" chest=") + str(d_c) + str(" salvo=") + str(d_s) + str(" jets=") + str(d_j) + str(" sweep=") + str(d_w) + str(" (20) shock=") + str(d_k) + str(" (22) fracture=") + str(d_f) + str(" (45) melee=") + str(d_m) + str(" (8) c4=") + str(d_o) + str(" (30)"))
			wpn2d.set("manual_controls", false)
			_smoke_heal()
			p1_2d.call("reset_state", P1_2D_SPAWN)
			p2_2d.call("reset_state", P2_2D_SPAWN)
	if DisplayServer.get_name() != "headless":
		await get_tree().create_timer(0.3).timeout
		await _smoke_shot("aegis_smoke_5_2d")
	GameManager.is_3d_mode = true
	GameManager.mode_changed.emit(true)
	await get_tree().create_timer(0.45).timeout
	_slog(str("[SMOKE] swapped_to_3d cam_valid=") + str((cam != null and is_instance_valid(cam))) + str(" fov=") + str((cam.fov if cam else 0.0)) + str(" cam_pos=") + str((cam.global_position if cam else Vector3.ZERO)) + str(" yaw=") + str((cam.call("get_yaw") if cam else 0.0)))
	await get_tree().create_timer(0.3).timeout
	_slog(str("[SMOKE] DONE"))
	_dump_smoke()
	get_tree().quit()



## --ai-probe: automated playtest of the armed 3D AI fighter ("vs AI (Human Blue)").
## Boots a 1v1 round with the AI driving P1 (Iron Man), keeps the arena in 3D and
## the human target topped up, and logs what the AI does: attacks used, damage per
## attack, distance band, air time.
func _run_ai_probe() -> void:
	await get_tree().create_timer(0.2).timeout
	GameManager.ai_mode = true
	GameManager.ai_plays_as = 1
	GameManager.ai_difficulty = 2
	for a in OS.get_cmdline_user_args():
		if String(a).begins_with("--ai-probe-as="):
			GameManager.ai_plays_as = int(String(a).split("=")[1])
		elif String(a).begins_with("--ai-probe-diff="):
			GameManager.ai_difficulty = int(String(a).split("=")[1])
	GameManager.is_3d_mode = true
	_start_game()
	await get_tree().create_timer(0.5).timeout
	if GameManager.timer:
		GameManager.timer.stop()
	var wt = GameManager.get("_warning_timer")
	if wt:
		wt.stop()
	var ai = ai_controller
	var wpn = p1_3d.get("_weapon") if p1_3d else null
	var cam = env_3d.get_node_or_null("Camera3D") if env_3d else null
	if cam and p1_3d:
		_slog(str("[AIPROBE] default_cam_target=") + str(cam.get("target")) + str(" p2_3d=") + str(p2_3d))
		# Spectate the AI fighter: its camera must chase the fighter's facing/altitude.
		cam.call("set_targets", [p1_3d, p2_3d])
		cam.call("reset_view")
	_slog(str("[AIPROBE] start ai=") + str(ai != null) + str(" pid=") + str((ai.get("ai_player_id") if ai else -1)) + str(" diff=") + str((ai.get("ai_difficulty") if ai else -1)) + str(" p1_iron=") + str((p1_3d.get("_is_iron_man") if p1_3d else null)) + str(" weapon=") + str(wpn != null))
	if ai == null or wpn == null or p1_3d == null or p2_3d == null:
		_slog("[AIPROBE] ABORT missing ai/weapon/player")
		get_tree().quit()
		return
	var t: float = 0.0
	var air_time: float = 0.0
	var min_d: float = 999.0
	var max_d: float = 0.0
	var last_logged: int = 0
	var states_seen: Dictionary = {}
	var dmg_by_attack: Dictionary = {}
	var ant_ai = p2_3d.get("_ant")
	var last_p1_hp: float = float(GameManager.get_health(1))
	var last_ant_size: String = String(ant_ai.get("size_name")) if ant_ai else ""
	var ant_dmg_total: float = 0.0
	var ant_punches0: int = int(ant_ai.get("punches")) if ant_ai else 0
	var ant_stomps0: int = int(ant_ai.get("stomps")) if ant_ai else 0
	var last_hp: float = float(GameManager.get_health(2))
	var t_end: float = 24.0
	var shots: bool = DisplayServer.get_name() != "headless"
	var shot_i: int = 0
	while t < t_end:
		await get_tree().create_timer(0.1).timeout
		t += 0.1
		# Follow the AI's CURRENT body: after a Blue body-hop the original p2_3d is
		# an abandoned shell and the brain drives a clone.
		var lb3 = ai.get("_body_3d")
		if lb3 == null or not is_instance_valid(lb3):
			lb3 = p2_3d
		var other3 = p2_3d
		if ai.get("ai_player_id") == 2 and lb3 != null:
			other3 = lb3
		var d: float = Vector2(p1_3d.global_position.x - (other3 as Node3D).global_position.x,
			p1_3d.global_position.z - (other3 as Node3D).global_position.z).length()
		min_d = minf(min_d, d)
		max_d = maxf(max_d, d)
		if bool(p1_3d.get("_flying")):
			air_time += 0.1
		var hp: float = float(GameManager.get_health(2))
		if hp < last_hp - 0.05:
			var atk: String = str(ai.get("_f_atk"))
			if atk == "":
				atk = "(idle)"
			dmg_by_attack[atk] = float(dmg_by_attack.get(atk, 0.0)) + (last_hp - hp)
			last_hp = hp
		if hp < 50.0:
			# Keep the human target alive so the round never ends mid-probe.
			_smoke_heal()
			last_hp = float(GameManager.get_health(2))
		# AI as Blue (unarmed 3D defender): watch the Ant-Man kit in action.
		if lb3 != null and lb3 != p2_3d:
			var a2 = lb3.get("_ant")
			if a2 != null and is_instance_valid(a2):
				if ant_ai == null or ant_ai != a2:
					ant_ai = a2
					_slog(str("[AIPROBE] t=") + str(snappedf(t, 0.1)) + str(" hopped_to=") + str(lb3) + str(" ant=") + str(a2))
		if ant_ai:
			var p1_hp: float = float(GameManager.get_health(1))
			if p1_hp < last_p1_hp - 0.05:
				ant_dmg_total += last_p1_hp - p1_hp
				_slog(str("[AIPROBE] t=") + str(snappedf(t, 0.1)) + str(" ant_hit dmg=") + str(snappedf(last_p1_hp - p1_hp, 0.01)) + str(" size=") + str(ant_ai.get("size_name")) + str(" p1_hp=") + str(snappedf(p1_hp, 0.01)) + str(" dist=") + str(snappedf(d, 0.01)))
			last_p1_hp = p1_hp
			var cur_size: String = String(ant_ai.get("size_name"))
			if cur_size != last_ant_size:
				last_ant_size = cur_size
				_slog(str("[AIPROBE] t=") + str(snappedf(t, 0.1)) + str(" ant_size=") + str(cur_size) + str(" scale=") + str(snappedf(float(ant_ai.get("size_cur")), 0.01)) + str(" dist=") + str(snappedf(d, 0.01)) + str(" p1_hp=") + str(snappedf(p1_hp, 0.01)))
			if p1_hp < 50.0:
				_smoke_heal()
				last_p1_hp = float(GameManager.get_health(1))
		states_seen[int(ai.get("_f_state"))] = true
		var fl: Array = ai.get("_f_log")
		while last_logged < fl.size():
			_slog(str("[AIPROBE] t=") + str(snappedf(t, 0.1)) + str(" attack=") + str(fl[last_logged]) + str(" p1=") + str(p1_3d.global_position.snapped(Vector3.ONE * 0.01)) + str(" p2=") + str(p2_3d.global_position.snapped(Vector3.ONE * 0.01)))
			last_logged += 1
		if shots and shot_i < 4 and t >= 1.5 + float(shot_i) * 5.5:
			shot_i += 1
			if cam:
				_slog(str("[AIPROBE] cam t=") + str(snappedf(t, 0.1)) + str(" yaw=") + str(snappedf(float(cam.call("get_yaw")), 0.01)) + str(" rig_yaw=") + str(snappedf(float(p1_3d.get("_visual_yaw")), 0.01)) + str(" pitch=") + str(snappedf(float(cam.get("_pitch")), 0.01)) + str(" fov=") + str(snappedf(float(cam.fov), 0.1)) + str(" cam_pos=") + str(cam.global_position.snapped(Vector3.ONE * 0.01)) + str(" p1=") + str(p1_3d.global_position.snapped(Vector3.ONE * 0.01)))
			await _smoke_shot("ai_probe_%d" % shot_i)
	# ── C4 bomb check (T): lob one at a target 6 m ahead and confirm the AI
	#    self-detonation in Bomb.gd fires (bomb leaves the stuck group).
	var bhp: float = float(GameManager.get_health(2))
	if bhp < 50.0:
		_smoke_heal()
		bhp = float(GameManager.get_health(2))
	var adir: Vector3 = ai.get("_virt_aim_dir_3d")
	adir.y = 0.0
	if adir.length_squared() < 0.01:
		adir = Vector3(1, 0, 0)
	adir = adir.normalized()
	p2_3d.global_position = Vector3(p1_3d.global_position.x + adir.x * 6.0, 0.05, p1_3d.global_position.z + adir.z * 6.0)
	p2_3d.velocity = Vector3.ZERO
	await get_tree().create_timer(0.25).timeout
	wpn.call("_handle_press", "bomb")
	await get_tree().create_timer(0.9).timeout
	var b1: int = get_tree().get_nodes_in_group("sticky_bombs_3d").size()
	await get_tree().create_timer(3.6).timeout
	var b2: int = get_tree().get_nodes_in_group("sticky_bombs_3d").size()
	_slog(str("[AIPROBE] bomb stuck=") + str(b1) + str(" left_after=") + str(b2) + str(" window_dmg=") + str(bhp - float(GameManager.get_health(2))))
	var fl2: Array = ai.get("_f_log")
	var counts: Dictionary = {}
	for k in fl2:
		counts[k] = int(counts.get(k, 0)) + 1
	_slog(str("[AIPROBE] summary time=") + str(t_end) + str(" attacks=") + str(fl2.size()) + str(" counts=") + str(counts))
	_slog(str("[AIPROBE] dmg_by_attack=") + str(dmg_by_attack))
	_slog(str("[AIPROBE] dist min=") + str(snappedf(min_d, 0.01)) + str(" max=") + str(snappedf(max_d, 0.01)) + str(" air_time=") + str(snappedf(air_time, 0.1)) + str(" states=") + str(states_seen.keys()))
	_slog(str("[AIPROBE] p1_pos=") + str(p1_3d.global_position.snapped(Vector3.ONE * 0.01)) + str(" flying=") + str(p1_3d.get("_flying")) + str(" p2_pos=") + str(p2_3d.global_position.snapped(Vector3.ONE * 0.01)) + str(" p2_hp=") + str(GameManager.get_health(2)) + str(" p1_hp=") + str(GameManager.get_health(1)))
	if ant_ai:
		_slog(str("[AIPROBE] antman state=") + str(ant_ai.call("ant_state")) + str(" total_dmg=") + str(snappedf(ant_dmg_total, 0.1)) + str(" punches=") + str(int(ant_ai.get("punches")) - ant_punches0) + str(" stomps=") + str(int(ant_ai.get("stomps")) - ant_stomps0))
	_slog("[AIPROBE] DONE")
	_dump_smoke()
	get_tree().quit()


var _smoke_lines: Array = []

func _slog(s: String) -> void:
	printerr(s)
	_smoke_lines.append(s)
	var f := FileAccess.open("res://_smoke_result.txt", FileAccess.READ_WRITE)
	if f == null:
		f = FileAccess.open("res://_smoke_result.txt", FileAccess.WRITE)
	if f:
		f.seek_end()
		f.store_line(s)
		f.close()

func _smoke_heal() -> void:
	var h = GameManager.get("_health")
	if h is Dictionary:
		h[1] = GameManager.max_health
		h[2] = GameManager.max_health
	GameManager.health_changed.emit(1, GameManager.max_health, GameManager.max_health)
	GameManager.health_changed.emit(2, GameManager.max_health, GameManager.max_health)


func _smoke_place_2d(x2: float, x1: float) -> void:
	if p2_2d and is_instance_valid(p2_2d):
		p2_2d.global_position = Vector2(x2, 324.0)
		p2_2d.velocity = Vector2.ZERO
	if p1_2d and is_instance_valid(p1_2d):
		p1_2d.global_position = Vector2(x1, 324.0)
		p1_2d.velocity = Vector2.ZERO


func _dump_smoke() -> void:
	var f := FileAccess.open("res://_smoke_result.txt", FileAccess.WRITE)
	if f:
		f.store_string("\n".join(PackedStringArray(_smoke_lines)))
		f.close()

func _smoke_shot(tag: String) -> void:
	await RenderingServer.frame_post_draw
	var vp := get_viewport()
	if vp == null:
		return
	var img := vp.get_texture().get_image()
	if img == null:
		return
	img.save_png("res://" + tag + ".png")
	var small: Image = img.duplicate()
	var sw: int = 800
	small.resize(sw, int(float(sw) * float(img.get_height()) / float(img.get_width())), Image.INTERPOLATE_LANCZOS)
	small.save_jpg("res://" + tag + ".jpg", 0.82)
	_slog(str("[SMOKE] shot=") + str(tag) + str(" ") + str(img.get_width()) + str("x") + str(img.get_height()))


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
	if env_3d and not (NetworkManager and NetworkManager.is_online):
		var cam3d = env_3d.get_node_or_null("Camera3D")
		if cam3d:
			cam3d.set("target", _human_3d())
			if cam3d.has_method("reset_view"):
				cam3d.call("reset_view")


## The human's 3D fighter: P1 normally, P2 in "vs AI (Human Blue)" (ai_plays_as == 1).
func _human_3d() -> Node3D:
	if GameManager and GameManager.ai_mode and GameManager.ai_plays_as == 1:
		return p2_3d
	return p1_3d


## The human's 2D fighter: Blue (P2) normally, Red (P1) in "vs AI (Human Red)"
## (ai_plays_as == 2) — matches _human_3d() so the camera always stays on the human.
func _human_2d() -> Node2D:
	if GameManager and GameManager.ai_mode and GameManager.ai_plays_as == 2:
		return p1_2d
	return p2_2d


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
				clampf(p1_3d.global_position.x * 32.0, -368.0, 368.0),
				clampf(p1_3d.global_position.z * 32.0, -368.0, 368.0)
			)
			p1_2d.velocity = Vector2.ZERO
		if p2_3d and p2_2d:
			p2_2d.global_position = Vector2(
				clampf(p2_3d.global_position.x * 32.0, -368.0, 368.0),
				clampf(p2_3d.global_position.z * 32.0, -368.0, 368.0)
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

	# 3D: Iron Man (AEGIS arsenal) hunts the Blue Iron Man (shield kit).
	# 2D: Blue wields the AEGIS 2D attack kit; Iron Man is the unarmed grappler.
	if hud:
		var p1_lbl := hud.find_child("P1Label", true, false) as Label
		if p1_lbl:
			p1_lbl.text = "P1 — IRON MAN" if is_3d_mode else "P1 — IRON MAN (GRAPPLE)"
		var p2_lbl := hud.find_child("P2Label", true, false) as Label
		if p2_lbl:
			p2_lbl.text = "P2 — BLUE IRON MAN · ANT-MAN" if is_3d_mode else "P2 — BLUE ASSASSIN (AEGIS KIT)"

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
	# Follows the human's 3D fighter — P1 by default, P2 in "vs AI (Human Blue)"
	# where the AI drives P1. V switches between P1/P2.
	var cam_script := load("res://Scripts/CameraController3D.gd") as GDScript
	var cam := Camera3D.new()
	cam.name = "Camera3D"
	cam.position = Vector3(0, 18, 12)
	cam.rotation_degrees = Vector3(-58, 0, 0)
	cam.set_script(cam_script)
	var human3d: Node3D = _human_3d()
	var other3d: Node3D = p2_3d if human3d == p1_3d else p1_3d
	cam.set("target", human3d)
	env_3d.add_child(cam)
	# Wire both players AFTER add_child so _ready has run and the node is live
	cam.call("set_targets", [human3d, other3d])
	if cam.has_method("reset_view"):
		cam.call("reset_view")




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

	# --- 2D IS THE TOP-DOWN SHADOW OF THE 3D ARENA ---------------------------
	# Projection: 32 px = 1 m, 3D x -> 2D x, 3D z -> 2D y (height is dropped).
	# 3D floor is 24 x 24 m (x,z in ±12) => interior [-384, 384].
	# 3D outer walls are 25 x 1 m slabs centred on ±12.5 m => 800 x 32 px slabs
	# centred on ±400. Inner walls A/B/C are the same three boxes as in 3D.

	# Backdrop
	var bg_box := ColorRect.new()
	bg_box.size = Vector2(1600, 1200)
	bg_box.position = Vector2(-800, -600)
	bg_box.color = Color(0.02, 0.03, 0.07)
	env_2d.add_child(bg_box)

	# Floor grid: same 3 m (96 px) spacing as the 3D floor glyph strips.
	var grid_col := Color(0.12, 0.45, 0.85, 0.35)
	for i in range(-12, 13, 3):
		var g: float = float(i) * 32.0
		var vline := ColorRect.new()
		vline.size = Vector2(2, 768)
		vline.position = Vector2(g - 1.0, -384.0)
		vline.color = grid_col
		env_2d.add_child(vline)
		var hline := ColorRect.new()
		hline.size = Vector2(768, 2)
		hline.position = Vector2(-384.0, g - 1.0)
		hline.color = grid_col
		env_2d.add_child(hline)

	# Spawn pads: shadows of the 3D pads at (-8, 8) and (8, -8).
	_build_2d_spawn_pad(env_2d, Vector2(-256.0, 256.0), Color(1.0, 0.15, 0.1))
	_build_2d_spawn_pad(env_2d, Vector2(256.0, -256.0), Color(0.15, 0.45, 1.0))

	# Walls — same boxes and colours as the 3D build.
	var wall_col   := Color(0.10, 0.12, 0.18)   # 3D inner_mat
	var outer_col  := Color(0.12, 0.14, 0.20)   # 3D wall_mat
	var trim_red   := Color(1.0, 0.2, 0.1)      # 3D trim_red  (-Z and -X walls)
	var trim_blue  := Color(0.15, 0.45, 1.0)    # 3D trim_blue (+Z and +X walls)
	var inner_edge := Color(0.2, 0.7, 1.0)      # 3D inner wall top-edge glow

	# Outer walls — 25 x 1 m slabs at z = ±12.5 and x = ±12.5
	_add_2d_wall_neon(env_2d, Vector2(0, -400),  Vector2(800, 32), outer_col, trim_red)    # north (z = -12)
	_add_2d_wall_neon(env_2d, Vector2(0, 400),   Vector2(800, 32), outer_col, trim_blue)   # south (z = +12)
	_add_2d_wall_neon(env_2d, Vector2(-400, 0),  Vector2(32, 800), outer_col, trim_red)    # west  (x = -12)
	_add_2d_wall_neon(env_2d, Vector2(400, 0),   Vector2(32, 800), outer_col, trim_blue)   # east  (x = +12)

	# Inner maze walls — A (-4,-4) 8x1 m, B (0,0) 1x9 m, C (4,4) 8x1 m
	_add_2d_wall_neon(env_2d, Vector2(-128, -128), Vector2(256, 32), wall_col, inner_edge) # A
	_add_2d_wall_neon(env_2d, Vector2(0, 0),       Vector2(32, 288), wall_col, inner_edge) # B
	_add_2d_wall_neon(env_2d, Vector2(128, 128),   Vector2(256, 32), wall_col, inner_edge) # C

	# --- Player 1 (Iron Man — unarmed in 2D: he grapples) ---
	p1_2d = _make_player_2d(1, false, P1_2D_SPAWN, Color(0.85, 0.15, 0.15))
	env_2d.add_child(p1_2d)
	_add_2d_player_glow(p1_2d, Color(1.0, 0.2, 0.15))

	# --- Player 2 (Blue — armed in 2D with the AEGIS 2D attack kit) ---
	p2_2d = _make_player_2d(2, true, P2_2D_SPAWN, Color(0.20, 0.40, 1.0))
	env_2d.add_child(p2_2d)
	_add_2d_player_glow(p2_2d, Color(0.2, 0.6, 1.0))

	# --- 2D Camera ---
	var cam2d_script := load("res://Scripts/CameraController2D.gd") as GDScript
	var cam2d := Camera2D.new()
	cam2d.name = "Camera2D"
	cam2d.zoom = Vector2(0.95, 0.95)
	cam2d.set_script(cam2d_script)
	cam2d.set("target", _human_2d())
	env_2d.add_child(cam2d)


## 2D shadow of Main._build_stylized_spawn_pad(): 3.2 x 3.2 m base plate, 0.1 m
## ring trim at ±1.5 m, 1.2 x 1.2 m emblem core, plus a beacon glow.
func _build_2d_spawn_pad(parent: Node2D, pos: Vector2, team_col: Color) -> void:
	var pad := Node2D.new()
	pad.name = "SpawnPad2D"
	pad.position = pos
	parent.add_child(pad)

	var base := ColorRect.new()
	base.size = Vector2(102.4, 102.4)
	base.position = -base.size * 0.5
	base.color = Color(0.12, 0.14, 0.2)
	pad.add_child(base)

	for strip in [
			[Vector2(-51.2, -48.0 - 1.6), Vector2(102.4, 3.2)],
			[Vector2(-51.2,  48.0 - 1.6), Vector2(102.4, 3.2)],
			[Vector2(-48.0 - 1.6, -51.2), Vector2(3.2, 102.4)],
			[Vector2( 48.0 - 1.6, -51.2), Vector2(3.2, 102.4)]]:
		var r := ColorRect.new()
		r.position = strip[0]
		r.size = strip[1]
		r.color = team_col
		pad.add_child(r)

	var core := ColorRect.new()
	core.size = Vector2(38.4, 38.4)
	core.position = -core.size * 0.5
	core.color = team_col.lightened(0.2)
	pad.add_child(core)

	var glow := PointLight2D.new()
	glow.color = team_col
	glow.energy = 1.0
	glow.texture = _generate_radial_gradient_texture()
	glow.texture_scale = 1.2
	pad.add_child(glow)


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
	p1_label.name = "P1Label"
	p1_label.text = "P1 — IRON MAN"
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
	p2_label.name = "P2Label"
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
	pop_title.add_theme_font_size_override("font_size", 18)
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
	panel.position = Vector2(-430, -398)
	panel.size = Vector2(860, 796)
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
	margin.add_theme_constant_override("margin_left", 14)
	margin.add_theme_constant_override("margin_top", 12)
	margin.add_theme_constant_override("margin_right", 14)
	margin.add_theme_constant_override("margin_bottom", 12)
	vbox.add_child(margin)
	
	var content := VBoxContainer.new()
	content.add_theme_constant_override("separation", 3)
	margin.add_child(content)
	
	# Title
	var title := Label.new()
	title.text = "CONTROLS"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 26)
	title.add_theme_color_override("font_color", Color(0.3, 0.6, 1.0))
	content.add_child(title)
	
	var spacer1 := Control.new()
	spacer1.custom_minimum_size = Vector2(0, 4)
	content.add_child(spacer1)
	
	# P1 Section
	var p1_title := Label.new()
	p1_title.text = "PLAYER 1 — IRON MAN"
	p1_title.add_theme_font_size_override("font_size", 18)
	p1_title.add_theme_color_override("font_color", Color(0.85, 0.15, 0.15))
	content.add_child(p1_title)
	
	_add_help_line(content, "WASD / Space / Shift", "Move / Jump / Run + Flight Boost")
	_add_help_line(content, "R", "Iron Man Repulsor Flight (toggle)")
	_add_help_line(content, "Space / X (flying)", "Fly Up / Fly Down")
	_add_help_line(content, "Alt", "Crouch")
	_add_help_line(content, "LMB / RMB (hold)", "Palm Repulsor pulses / Twin Repulsor Beam (+ Aim Zoom)")
	_add_help_line(content, "1 / 2", "Core Burst (chest beam) / Shoulder Salvo (6 rockets)")
	_add_help_line(content, "3 (hold) / 4", "Fire Jets (flamethrower) / Solar Sweep (twin arm beams)")
	_add_help_line(content, "Q / X", "Shock Wave (6.5 m burst) / Fracture (long-range blast)")
	_add_help_line(content, "E (flying) / Shift ram", "Dive Slam (62 m/s dive) / Boost Ram")
	_add_help_line(content, "F", "Melee combo Jab-Cross-Kick (+W = Uppercut) / 2D Grapple")
	_add_help_line(content, "T / G", "Throw C4 Sticky Bomb / Detonate it")
	_add_help_line(content, "Ctrl+WASD / E (2D)", "Steer Grapple Reticle / Release Grapple (Red grapples in 2D)")
	
	var spacer2 := Control.new()
	spacer2.custom_minimum_size = Vector2(0, 8)
	content.add_child(spacer2)
	
	# P2 Section
	var p2_title := Label.new()
	p2_title.text = "PLAYER 2 — BLUE IRON MAN (3D) / BLUE ASSASSIN (2D)"
	p2_title.add_theme_font_size_override("font_size", 18)
	p2_title.add_theme_color_override("font_color", Color(0.2, 0.4, 0.95))
	content.add_child(p2_title)
	
	_add_help_line(content, "Arrows / RCtrl / RShift / Tab", "Move / Jump / Run / Crouch")
	_add_help_line(content, "K (hold)", "AEGIS Guard — blocks 82% of frontal damage (auto-faces attacker)")
	_add_help_line(content, "K (tap on impact)", "PERFECT GUARD parry — negates hit + riposte shockwave, 0.53 s invuln")
	_add_help_line(content, "5", "AEGIS FIELD — absorbs 3 attacks in 3.2 s (9 s recharge)")
	_add_help_line(content, "L / A+L / D+L", "Evade dash (invulnerability frames)")
	_add_help_line(content, "S + L", "Back Roll (invulnerability frames)")
	_add_help_line(content, "R (3D)", "ANT-MAN SHRINK toggle (0.24x) — tiny, fast, takes 42% damage")
	_add_help_line(content, "T (3D)", "ANT-MAN GIANT toggle (2.7x) — armoured (62%), slow, heavy hits")
	_add_help_line(content, "F / Enter / . (3D)", "Embiggen Punch — 6 / 12 / 32 dmg by size + knockback")
	_add_help_line(content, "G (3D)", "Pym Stomp — shockwave 1.5 m 8 / 2.6 m 15 / 4.8 m 34 dmg")
	_add_help_line(content, "LMB (3D)", "Plant Clone at Crosshair (then Q + 1-9 to hop)")
	_add_help_line(content, "LMB / RMB (2D)", "AEGIS 2D Kit: Palm Repulsor / Twin Beam · 1 Burst · 2 Salvo · 3 Jets · 4 Sweep")
	_add_help_line(content, "Q / X / E / F / T / G (2D)", "Shock Wave · Fracture · Dive Slam · Melee (+W) · C4 throw / boom")
	_add_help_line(content, "C (2D)", "Switch 2D Camera View")
	
	var spacer3 := Control.new()
	spacer3.custom_minimum_size = Vector2(0, 8)
	content.add_child(spacer3)
	
	# General Controls
	var gen_title := Label.new()
	gen_title.text = "GENERAL"
	gen_title.add_theme_font_size_override("font_size", 18)
	gen_title.add_theme_color_override("font_color", Color(0.7, 0.7, 0.8))
	content.add_child(gen_title)
	
	_add_help_line(content, "Shift + ?", "Toggle This Help")
	_add_help_line(content, "Ctrl + R", "Restart Game")
	_add_help_line(content, "Mouse", "AEGIS Shoulder Camera Look")
	_add_help_line(content, "V", "Switch Camera Target (P1 ↔ P2)")
	_add_help_line(content, "P", "Force Dimension Swap")
	
	var spacer4 := Control.new()
	spacer4.custom_minimum_size = Vector2(0, 4)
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
	key_label.custom_minimum_size = Vector2(290, 0)
	key_label.add_theme_font_size_override("font_size", 14)
	key_label.add_theme_color_override("font_color", Color(1.0, 0.95, 0.7))
	hbox.add_child(key_label)
	
	var action_label := Label.new()
	action_label.text = action
	action_label.add_theme_font_size_override("font_size", 14)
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
