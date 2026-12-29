extends "res://Scripts/AIController.gd"
## CloneAIController.gd — defensive AI brain for Blue's idle decoy clones.
##
## Reuses AIController's maze navigation and LOS helpers so every decoy moves,
## evades Red, takes cover, raises its Aegis shield and occasionally drops a
## Glue Wall. Deliberately cannot plant more clones, body-hop, or attack:
## clones are mobile decoys, dispelled by a single weapon hit.

static var _shared_glue_cd: float = 0.0

var _clone_phase: float = 0.0
var _clone_glue_cd: float = 0.0
var _clone_decision_t: float = 0.0
var _clone_strafe_dir: float = 1.0
var _retired: bool = false


static func reset_shared_cd() -> void:
	_shared_glue_cd = 0.0


func setup_clone(clone: CharacterBody3D, enemy: CharacterBody3D, difficulty: int = 2) -> void:
	ai_player_id = 2
	ai_difficulty = clampi(difficulty, 0, 2)
	_body_3d = clone
	_body_2d = null
	_enemy_3d = enemy
	_enemy_2d = null
	_enabled = true
	_retired = false
	_clone_phase = randf() * TAU
	_clone_strafe_dir = 1.0 if randf() > 0.5 else -1.0
	_clone_glue_cd = randf() * 3.0 + 4.0
	_clone_decision_t = 0.0
	_hurt_timer = 0.0
	_init_nav()


## Called when the clone is dispelled or becomes real Blue via body-hop.
func retire() -> void:
	if _retired:
		return
	_retired = true
	_enabled = false
	_zero_virtual_inputs()
	if is_instance_valid(_body_3d):
		if _body_3d.get("ai_controller") == self:
			_body_3d.set("ai_controller", null)
	queue_free()


func get_virtual_input_3d() -> Dictionary:
	return {
		"move": _virt_move,
		"fire": false,
		"jump": _virt_jump,
		"weapon": -1,
		"aim_dir": _virt_aim_dir_3d,
		"cam_yaw": _ai_cam_yaw,
		"body_hop": 0,
		"implant_clone": null,
		"glue_wall": _virt_glue_wall,
		"lmb": false,
		"rmb": false,
		"flame": false,
		"press": "",
		"melee": false,
		"upper": false,
		"fly": false,
		"rise": 0.0,
		"boost": _virt_boost,
		"ant": "",
	}


func ack_oneshot_3d() -> void:
	_virt_glue_wall = null
	_virt_jump = false


## World geometry only (mask 1): other clones/bodies never count as cover.
func _clone_los() -> bool:
	if not is_instance_valid(_body_3d) or not is_instance_valid(_enemy_3d):
		return false
	var space := _body_3d.get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.create(
		_body_3d.global_position + Vector3.UP * 1.2,
		_enemy_3d.global_position + Vector3.UP * 0.9)
	q.collision_mask = 1
	q.exclude = [_body_3d.get_rid(), _enemy_3d.get_rid()]
	return space.intersect_ray(q).is_empty()


func _process(delta: float) -> void:
	var __pt := Time.get_ticks_usec()
	_clone_tick(delta)
	if is_instance_valid(GameManager):
		GameManager.prof_add("ai", __pt)


func _clone_tick(delta: float) -> void:
	if _retired:
		return
	if not is_instance_valid(_body_3d):
		retire()
		return
	if bool(_body_3d.get("is_idle_clone")) != true or bool(_body_3d.get("_is_dead")):
		retire()
		return
	if not is_instance_valid(GameManager) or not GameManager.is_3d_mode:
		_zero_virtual_inputs()
		return
	if not is_instance_valid(_enemy_3d) or bool(_enemy_3d.get("_is_dead")):
		_zero_virtual_inputs()
		return

	_shared_glue_cd = maxf(_shared_glue_cd - delta, 0.0)
	_clone_glue_cd = maxf(_clone_glue_cd - delta, 0.0)
	_clone_decision_t -= delta
	if _clone_decision_t <= 0.0:
		_clone_decision_t = 0.9 + randf() * 0.5
		if randf() < 0.35:
			_clone_strafe_dir = -_clone_strafe_dir

	var self_pos: Vector3 = _body_3d.global_position
	var enemy_pos: Vector3 = _enemy_3d.global_position
	var to_enemy: Vector3 = enemy_pos - self_pos
	var dist: float = to_enemy.length()
	if dist < 0.001:
		_zero_virtual_inputs()
		return

	var away := Vector3(-to_enemy.x, 0.0, -to_enemy.z).normalized()
	var evade_target: Vector3 = self_pos + away * (7.5 if ai_difficulty == 2 else 5.5)
	# Pull back toward the arena centre near the walls so decoys never get stuck.
	if absf(self_pos.x) > 9.5 or absf(self_pos.z) > 9.5:
		evade_target += (Vector3.ZERO - self_pos).normalized() * 5.0
	# Cover behind maze walls when Red is close or Blue is low (shared P2 health).
	if dist < 12.0 or _health_ratio(2) < 0.45:
		var cover := _find_best_cover_3d(self_pos)
		if cover != Vector3.ZERO:
			evade_target = cover
	# Per-clone lateral weave so decoys split up instead of stacking in a line.
	var perp := Vector3(-away.z, 0.0, away.x) * _clone_strafe_dir
	evade_target += perp * (3.5 + 1.5 * sin(Time.get_ticks_msec() * 0.003 + _clone_phase))

	var nav_dir: Vector2 = _get_nav_dir(Vector2(self_pos.x, self_pos.z), Vector2(evade_target.x, evade_target.z))
	_virt_move = nav_dir
	_ai_cam_yaw = atan2(nav_dir.x, nav_dir.y)
	_virt_aim_dir_3d = -away
	_virt_jump = (randf() < 0.012) if _body_3d.is_on_floor() else false
	_virt_boost = false
	_virt_glue_wall = null

	# Defensive Aegis shield: GameManager._live_p2_kit ignores idle clones,
	# so a clone shield never soaks a hit meant for the real Blue.
	var sh = _body_3d.get("_shield")
	if sh != null and is_instance_valid(sh):
		var los: bool = _clone_los()
		var threatened: bool = dist < 15.0 and los
		if threatened and float(sh.get("field_cd")) <= 0.0 and float(sh.get("field_t")) <= 0.0:
			sh.call("try_field")
		sh.call("set_guard", threatened and dist < 9.0 and float(sh.get("field_t")) <= 0.0)

	# Occasional Glue Wall between clone and Red (one per ~10 s across all clones).
	if _clone_glue_cd <= 0.0 and _shared_glue_cd <= 0.0 and dist <= 12.0 and _clone_los():
		var toward := Vector3(to_enemy.x, 0.0, to_enemy.z).normalized()
		_virt_glue_wall = self_pos + toward * clampf(dist * 0.45, 2.2, 4.0)
		_clone_glue_cd = 10.0 + randf() * 4.0
		_shared_glue_cd = 10.0
