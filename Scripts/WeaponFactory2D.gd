extends Node2D
## WeaponFactory2D.gd — the AEGIS attack arsenal ported into the State B (2D) arena.
## Attached to the armed 2D fighter (Blue, P2). Scale: 32 px = 1 m (2D shadow arena).
##
##   LMB ............ Palm Repulsor (12 dmg, cd 0.151 s, every 3rd shot TWIN 24)
##   RMB (hold) ..... Twin Repulsor Beam (6 dmg / 0.092 s)
##   1 .............. Core Burst (chest beam: 0.42 s charge + 0.36 s beam, 12 dmg ticks, cd 3.5)
##   2 .............. Shoulder Salvo (6 homing rockets x 8 dmg, area 1.5 m, cd 4.6)
##   3 (hold) ....... Fire Jets (5 dmg / 0.094 s, 15 m, max 3.1 s, cd 0.61 / 2.45)
##   4 .............. Solar Sweep (two sweeping arm beams +-66 deg, 20 dmg once, cd 6.8)
##   Q .............. Shock Wave (6.5 m radial, 22 dmg + knockback, cd 3.6 — shares cd with slam)
##   X .............. Fracture (0.31 s charge -> 70 m rupture blast, 4.5 m area, 45 dmg, cd 6)
##   E (airborne) ... Dive Slam (dives along the aim, 5 m blast, 40 dmg on contact)
##   F .............. Melee combo Jab / Cross / Kick (hold W on the 3rd = Uppercut)
##   T / G .......... Throw C4 / Detonate it (4 m area, 30 dmg)
##
## All 2D physics uses raycasts against walls (layer 1) + the other fighter (layer 2).
## Damage always goes through GameManager.apply_damage() so HP, HUD, knockback and
## the network sync stay identical to 3D.

const PX := 32.0

const DMG_PULSE := 12.0
const DMG_PULSE_TWIN := 24.0
const CD_PULSE := 0.151
const PULSE_RANGE := 14.0 * PX
const DMG_BEAM := 6.0
const CD_BEAM := 0.092
const BEAM_RANGE := 12.0 * PX
const DMG_JET := 5.0
const CD_JET := 0.094
const JET_RANGE := 15.0 * PX
const JET_TIME := 3.1
const DMG_CHEST := 12.0
const CHEST_TICK := 0.085
const CD_CHEST := 3.5
const CHEST_CHARGE := 0.42
const CHEST_BEAM_DUR := 0.36
const CHEST_RANGE := 16.0 * PX
const DMG_SALVO := 8.0
const CD_SALVO := 4.6
const SALVO_COUNT := 6
const SALVO_AREA := 1.5 * PX
const DMG_SWEEP := 20.0
const CD_SWEEP := 6.8
const SWEEP_RANGE := 32.0 * PX
const DMG_SHOCK := 22.0
const SHOCK_RADIUS := 6.5 * PX
const CD_SHOCK := 3.6
const DMG_FRACTURE := 45.0
const FRACTURE_RADIUS := 4.5 * PX
const FRACTURE_RANGE := 70.0 * PX
const CD_FRACTURE := 6.0
const DMG_SLAM := 40.0
const SLAM_RADIUS := 5.0 * PX
const MELEE_DMG := [8.0, 10.0, 16.0, 18.0]
const MELEE_DUR := [0.365, 0.435, 0.58, 0.593]
const MELEE_REACH := 2.1 * PX
const DMG_BOMB := 30.0
const BOMB_RADIUS := 4.0 * PX
const CD_BOMB := 1.0

const CYAN := Color(0.50, 0.93, 1.0)
const CORE_COL := Color(0.62, 0.96, 1.0)
const SWEEP_COL := Color(1.0, 0.28, 0.32)
const JET_COL := Color(1.0, 0.55, 0.16)
const FRACT_COL := Color(1.0, 0.68, 0.32)
const ROCKET_COL := Color(1.0, 0.74, 0.38)

var manual_controls: bool = false
var manual_aim: Vector2 = Vector2(200.0, 0.0)
var slam_diving: bool = false
var stats_shots: int = 0

var _player: CharacterBody2D
var _player_id: int = 2
var _t: float = 0.0

var _ctrl_lmb: bool = false
var _ctrl_rmb: bool = false
var _ctrl_flame: bool = false
var _ctrl_press: String = ""

var _cd: Dictionary = {"chest": 0.0, "salvo": 0.0, "flame": 0.0, "sweep": 0.0,
	"shock": 0.0, "fracture": 0.0, "slam": 0.0, "bomb": 0.0}
var _pulse_cd: float = 0.0
var _beam_cd: float = 0.0
var _jet_cd: float = 0.0
var _ai_cd: float = 0.0
var _pulse_i: int = 0

var _action: String = ""
var _action_t: float = 0.0
var _tick_acc: float = 0.0
var _salvo_i: int = 0
var _salvo_t: float = 0.0
var _sweep_hit: bool = false
var _fract_done: bool = false

var _jet_on: bool = false
var _jet_t: float = 0.0

var _melee_idx: int = 0
var _melee_t: float = 0.0
var _melee_run: bool = false
var _melee_delivered: bool = false
var _melee_chain_life: float = 0.0

var _slam_t: float = 0.0
var _rockets: Array = []
var _c4: Dictionary = {}

# visuals
var _fx: Node2D
var _add_mat: CanvasItemMaterial
var _beam_nodes: Array = []
var _core_node: Line2D
var _sweep_nodes: Array = []
var _jet_nodes: Array = []
var _charge_orb: Polygon2D
var _built: bool = false


func init(player: CharacterBody2D, pid: int) -> void:
	_player = player
	_player_id = pid


# ── Public API (same shape as the 3D WeaponFactory) ──────────────────────────
func set_controls(lmb: bool, rmb: bool, flame: bool, press: String) -> void:
	_ctrl_lmb = lmb
	_ctrl_rmb = rmb
	_ctrl_flame = flame
	if press != "":
		_ctrl_press = press


func clear_controls() -> void:
	_ctrl_lmb = false
	_ctrl_rmb = false
	_ctrl_flame = false
	_ctrl_press = ""
	if _jet_on:
		_jet_on = false
		_cd["flame"] = 2.45 if _jet_t > 2.0 else 0.61


func clear_all() -> void:
	for r in _rockets:
		var n = r.get("node")
		if n != null and is_instance_valid(n):
			n.queue_free()
	_rockets.clear()
	if not _c4.is_empty():
		var cn = _c4.get("node")
		if cn != null and is_instance_valid(cn):
			cn.queue_free()
		_c4 = {}
	_action = ""
	_action_t = 0.0
	_melee_run = false
	_melee_t = 0.0
	_melee_delivered = false
	_melee_idx = 0
	_melee_chain_life = 0.0
	_jet_on = false
	_jet_t = 0.0
	slam_diving = false
	_slam_t = 0.0
	_ctrl_lmb = false
	_ctrl_rmb = false
	_ctrl_flame = false
	_ctrl_press = ""
	_ai_cd = 0.0
	for k in _cd.keys():
		_cd[k] = 0.0
	_pulse_cd = 0.0
	_beam_cd = 0.0
	_jet_cd = 0.0
	_pulse_i = 0
	if _built:
		_hide_persistent()


func _hide_persistent() -> void:
	for n in _beam_nodes:
		if n != null and is_instance_valid(n):
			n.visible = false
	for n in _sweep_nodes:
		if n != null and is_instance_valid(n):
			n.visible = false
	for n in _jet_nodes:
		if n != null and is_instance_valid(n):
			n.visible = false
	if _core_node != null and is_instance_valid(_core_node):
		_core_node.visible = false
	if _charge_orb != null and is_instance_valid(_charge_orb):
		_charge_orb.visible = false


func get_weapon_name(w: int) -> String:
	match w:
		0: return "PALM REPULSOR"
		1: return "TWIN REPULSOR BEAM"
		2: return "FIRE JETS"
	return "AEGIS 2D KIT"


## AI trigger (2D brain sets fire=true while it has line of sight).
func try_fire() -> void:
	if _ai_cd > 0.0 or not _alive_armed():
		return
	if _action != "" or _melee_run or slam_diving:
		return
	_fire_pulse()
	_ai_cd = CD_PULSE + 0.05


# ── Main loop ────────────────────────────────────────────────────────────────
func tick(delta: float) -> void:
	var __pt := Time.get_ticks_usec()
	tick_prof(delta)
	GameManager.prof_add("wpn2d", __pt)


func tick_prof(delta: float) -> void:
	if _player == null or not is_instance_valid(_player):
		return
	_t += delta
	if not _built:
		_build_visuals()
	_pulse_cd = maxf(0.0, _pulse_cd - delta)
	_ai_cd = maxf(0.0, _ai_cd - delta)
	for k in _cd.keys():
		_cd[k] = maxf(0.0, float(_cd[k]) - delta)
	if _melee_chain_life > 0.0:
		_melee_chain_life = maxf(0.0, _melee_chain_life - delta)
		if _melee_chain_life <= 0.0:
			_melee_idx = 0

	_hide_persistent()
	_tick_melee(delta)
	_tick_action(delta)
	_tick_rockets(delta)
	_tick_c4(delta)
	if slam_diving:
		_slam_t += delta
		if _player.is_on_floor() or _player.is_on_wall() or _player.is_on_ceiling() or _slam_t > 1.1:
			slam_diving = false
			_blast(_origin(), SLAM_RADIUS, DMG_SLAM, 460.0, CORE_COL)

	var alive: bool = _alive_armed()
	if _is_ai():
		_tick_ai(delta, alive)
		return
	if not manual_controls:
		_poll_human()
	var can_fire: bool = alive and _action == "" and not _melee_run and not slam_diving
	if can_fire:
		if _ctrl_lmb and _pulse_cd <= 0.0:
			_fire_pulse()
		if _ctrl_rmb:
			_arm_beam(delta)
		_arm_flame(delta)
		if _ctrl_press != "":
			_handle_press(_ctrl_press)
	else:
		if _jet_on:
			_jet_on = false
			_cd["flame"] = 2.45 if _jet_t > 2.0 else 0.61
	_ctrl_press = ""


func _poll_human() -> void:
	var fire_act: String = "p%d_fire" % _player_id
	var act_down: bool = InputMap.has_action(fire_act) and Input.is_action_pressed(fire_act)
	_ctrl_lmb = GameManager.is_bound_pressed("p1_primary") or act_down
	_ctrl_rmb = GameManager.is_bound_pressed("p1_beam")
	_ctrl_flame = GameManager.is_bound_pressed("p1_jets")
	var p: String = ""
	var hop_mod: bool = GameManager.is_bound_pressed("p2_hop_mod")
	if GameManager.is_bound_pressed("p1_core") and not hop_mod:
		p = "chest"
	elif GameManager.is_bound_pressed("p1_salvo") and not hop_mod:
		p = "salvo"
	elif GameManager.is_bound_pressed("p1_sweep") and not hop_mod:
		p = "sweep"
	elif GameManager.is_bound_pressed("p1_shock"):
		p = "shock"
	elif GameManager.is_bound_pressed("p1_fracture"):
		p = "fracture"
	elif GameManager.is_bound_pressed("p1_slam"):
		p = "slam"
	elif GameManager.is_bound_pressed("p1_bomb"):
		p = "bomb"
	elif GameManager.is_bound_pressed("p1_detonate"):
		p = "detonate"
	elif GameManager.is_bound_pressed("p1_melee"):
		p = "melee"
	if p != "":
		_ctrl_press = p


func _handle_press(name: String) -> void:
	match name:
		"melee":
			_start_melee()
		_:
			_try_special(name, "")


func _tick_ai(delta: float, alive: bool) -> void:
	if not alive:
		return
	var c = _player.get("ai_controller")
	if c == null or not is_instance_valid(c) or not c.has_method("get_virtual_input_2d"):
		return
	var inp: Dictionary = c.call("get_virtual_input_2d")
	var e := _enemy()
	if e == null:
		return
	var d: float = e.global_position.distance_to(_player.global_position)
	var los: bool = _los(_origin(), e.global_position)
	if bool(inp.get("fire", false)) and los:
		try_fire()
		if d < SHOCK_RADIUS * 0.8 and float(_cd["shock"]) <= 0.0:
			_try_special("shock", "SHOCK WAVE")
		elif d > 160.0 and float(_cd["salvo"]) <= 0.0 and _action == "":
			_try_special("salvo", "SHOULDER SALVO")
		elif d > 230.0 and float(_cd["fracture"]) <= 0.0 and _action == "" and randf() < 1.5 * delta:
			_try_special("fracture", "FRACTURE")
	elif d < MELEE_REACH * 0.8 and los:
		_start_melee()


# ── Geometry / targeting helpers ─────────────────────────────────────────────
## Opposite-parity team, any PID in the roster; nearest enemy for auto-aim.
func _is_enemy_node2d(col) -> bool:
	if col == null or not (col is Node2D):
		return false
	var n := col as Node2D
	if n == _player or n.get("is_idle_clone") == true or n.get("_is_dead") == true:
		return false
	var pid = n.get("player_id")
	if pid == null:
		return false
	var tid := int(pid)
	return tid > 0 and tid != _player_id and (tid % 2) != (_player_id % 2)


func _enemy_pid2d(col) -> int:
	if col == null or not (col is Node):
		return 0
	var pid = (col as Node).get("player_id")
	return int(pid) if pid != null else 0


func _enemies_2d() -> Array:
	var out: Array = []
	if _player == null or not _player.is_inside_tree():
		return out
	var seen: Dictionary = {}
	for entry in NetworkManager.get_roster():
		var pid := int(entry.get("pid", 0))
		if pid <= 0 or (pid % 2) == (_player_id % 2):
			continue
		for n in get_tree().get_nodes_in_group("p%d_body_2d" % pid):
			if is_instance_valid(n) and not seen.has(n) and _is_enemy_node2d(n):
				seen[n] = true
				out.append(n)
	return out


func _damage_target(node: Node, dmg: float, kind: String = "") -> void:
	if GameManager and dmg > 0.0:
		GameManager.combat_hit(_player_id, _enemy_pid2d(node), dmg, kind)


func _is_ai() -> bool:
	if _player == null:
		return false
	var c = _player.get("ai_controller")
	return c != null and is_instance_valid(c)


func _alive_armed() -> bool:
	if _player == null or not is_instance_valid(_player) or GameManager == null:
		return false
	if not GameManager.is_armed(_player_id) or GameManager.is_3d_mode:
		return false
	if bool(_player.get("_is_dead")) or bool(_player.get("_has_won")):
		return false
	return true


func _enemy() -> Node2D:
	if _player == null:
		return null
	var best: Node2D = null
	var best_d: float = INF
	var o: Vector2 = _origin()
	for e in _enemies_2d():
		var n2 := e as Node2D
		if n2 == null:
			continue
		var d: float = n2.global_position.distance_squared_to(o)
		if d < best_d:
			best_d = d
			best = n2
	return best


func _origin() -> Vector2:
	return _player.global_position


func _aim_point() -> Vector2:
	if _is_ai():
		var c = _player.get("ai_controller")
		if c != null and is_instance_valid(c) and c.has_method("get_virtual_input_2d"):
			var d: Dictionary = c.call("get_virtual_input_2d")
			return d.get("mouse_world", _origin() + Vector2.RIGHT * 160.0)
	if manual_controls:
		return manual_aim
	return _player.get_global_mouse_position()


func _aim_dir() -> Vector2:
	var d: Vector2 = _aim_point() - _origin()
	if d.length() < 4.0:
		return Vector2.RIGHT
	return d.normalized()


func _muzzle(dir: Vector2) -> Vector2:
	return _origin() + dir * 24.0


func _cast(from: Vector2, to: Vector2, mask: int = 3) -> Dictionary:
	if _player == null:
		return {}
	var space := _player.get_world_2d().direct_space_state
	if space == null:
		return {}
	var q := PhysicsRayQueryParameters2D.create(from, to, mask)
	q.exclude = [_player.get_rid()]
	return space.intersect_ray(q)


func _los(from: Vector2, to: Vector2) -> bool:
	return _cast(from, to, 1).is_empty()


## Instant ray attack. Returns the hit/end point for visuals.
func _hit_scan(from: Vector2, dir: Vector2, rng: float, dmg: float) -> Vector2:
	var to: Vector2 = from + dir * rng
	var hit := _cast(from, to)
	var endp: Vector2 = to
	if not hit.is_empty():
		endp = hit.get("position", to)
		if dmg > 0.0:
			var col = hit.get("collider")
			if _is_enemy_node2d(col):
				_damage_target(col as Node, dmg)
	return endp


## Area attack with knockback (shock wave / slam / rockets / C4 / fracture impact).
func _blast(center: Vector2, radius: float, dmg: float, push: float, col: Color) -> void:
	for e in _enemies_2d():
		if e.global_position.distance_to(center) > radius + 12.0:
			continue
		if not _los(center, e.global_position):
			continue
		_damage_target(e, dmg)
		if e is CharacterBody2D and push > 0.0:
			var d: Vector2 = e.global_position - center
			if d.length() < 1.0:
				d = Vector2.UP
			(e as CharacterBody2D).velocity += d.normalized() * push
	_spawn_ring(center, radius, col, 0.36)
	_spawn_orb(center, radius * 0.4, Color(col.r, col.g, col.b, 0.35), 0.24)


# ── Primaries ────────────────────────────────────────────────────────────────
func _fire_pulse() -> void:
	var dir: Vector2 = _aim_dir()
	_pulse_i += 1
	var twin: bool = (_pulse_i % 3 == 0)
	var dmg: float = DMG_PULSE_TWIN if twin else DMG_PULSE
	var from: Vector2 = _muzzle(dir)
	var endp: Vector2 = _hit_scan(from, dir, PULSE_RANGE, dmg)
	_spawn_tracer(from, endp, CYAN, 8.0 if twin else 4.5)
	_spawn_tracer(from, endp, Color(1.0, 1.0, 1.0, 0.85), 2.0)
	_spawn_orb(endp, 9.0, Color(0.7, 0.95, 1.0, 0.75), 0.12)
	if twin:
		for sgn in [-1.0, 1.0]:
			var off: Vector2 = dir.orthogonal() * 10.0 * float(sgn)
			var e2: Vector2 = _hit_scan(from + off, dir, PULSE_RANGE, 0.0)
			_spawn_tracer(from + off, e2, CYAN, 3.5)
	_pulse_cd = CD_PULSE
	stats_shots += 1


func _arm_beam(delta: float) -> void:
	var dir: Vector2 = _aim_dir()
	var from: Vector2 = _muzzle(dir)
	_beam_cd -= delta
	var dmg: float = 0.0
	if _beam_cd <= 0.0:
		_beam_cd = CD_BEAM
		dmg = DMG_BEAM
	var endp: Vector2 = _hit_scan(from, dir, BEAM_RANGE, dmg)
	var op: Vector2 = dir.orthogonal()
	for i in range(_beam_nodes.size()):
		var nd: Line2D = _beam_nodes[i]
		var off: Vector2 = op * (8.0 if i == 0 else -8.0)
		nd.visible = true
		nd.points = PackedVector2Array([from + off, endp + off])
	_spawn_orb(endp, 9.0, Color(0.7, 0.95, 1.0, 0.55), 0.09)


func _arm_flame(delta: float) -> void:
	if not _ctrl_flame:
		if _jet_on:
			_jet_on = false
			_cd["flame"] = 2.45 if _jet_t > 2.0 else 0.61
		return
	if float(_cd["flame"]) > 0.0:
		if _jet_on:
			_jet_on = false
		return
	if not _jet_on:
		_jet_on = true
		_jet_t = 0.0
		_jet_cd = 0.0
	_jet_t += delta
	if _jet_t > JET_TIME:
		_jet_on = false
		_cd["flame"] = 2.45
		return
	var dir: Vector2 = _aim_dir()
	var from: Vector2 = _muzzle(dir)
	_jet_cd -= delta
	var dmg: float = 0.0
	if _jet_cd <= 0.0:
		_jet_cd = CD_JET
		dmg = DMG_JET
	var endp: Vector2 = _hit_scan(from, dir, JET_RANGE, dmg)
	var reach: float = from.distance_to(endp)
	var spread: float = deg_to_rad(9.0 + 4.0 * sin(_t * 31.0))
	for i in range(_jet_nodes.size()):
		var sgn: float = 1.0 if i == 0 else -1.0
		var nd: Line2D = _jet_nodes[i]
		nd.visible = true
		var edge: Vector2 = from + dir.rotated(spread * sgn) * reach
		nd.points = PackedVector2Array([from, edge])
	_spawn_orb(endp, 13.0, Color(1.0, 0.5, 0.15, 0.5), 0.09)


# ── Specials ─────────────────────────────────────────────────────────────────
func _try_special(name: String, label: String = "") -> void:
	if _player == null or not _alive_armed():
		return
	if _action != "" or _melee_run or slam_diving:
		return
	match name:
		"chest":
			if float(_cd["chest"]) > 0.0:
				return
			_cd["chest"] = CD_CHEST
			_action = "chest"
			_action_t = 0.0
			_tick_acc = 0.0
		"salvo":
			if float(_cd["salvo"]) > 0.0:
				return
			_cd["salvo"] = CD_SALVO
			_action = "salvo"
			_action_t = 0.0
			_salvo_i = 0
			_salvo_t = 0.0
		"sweep":
			if float(_cd["sweep"]) > 0.0:
				return
			_cd["sweep"] = CD_SWEEP
			_action = "sweep"
			_action_t = 0.0
			_sweep_hit = false
		"shock":
			if float(_cd["shock"]) > 0.0:
				return
			_cd["shock"] = CD_SHOCK
			_cd["slam"] = CD_SHOCK
			_blast(_origin(), SHOCK_RADIUS, DMG_SHOCK, 520.0, CYAN)
		"fracture":
			if float(_cd["fracture"]) > 0.0:
				return
			_cd["fracture"] = CD_FRACTURE
			_action = "fracture"
			_action_t = 0.0
			_fract_done = false
		"slam":
			if float(_cd["slam"]) > 0.0:
				return
			if _player.is_on_floor() or _player.is_on_wall() or _player.is_on_ceiling():
				return
			_cd["slam"] = CD_SHOCK
			_cd["shock"] = CD_SHOCK
			slam_diving = true
			_slam_t = 0.0
			_player.velocity = _aim_dir() * 1900.0
		"bomb":
			if float(_cd["bomb"]) > 0.0 or not _c4.is_empty():
				return
			_cd["bomb"] = CD_BOMB
			_throw_c4()
		"detonate":
			_detonate_c4()
			_cd["bomb"] = CD_BOMB
		_:
			return
	if label != "" and GameManager:
		GameManager.pop_weapon_name(_player_id, label)


func _tick_action(delta: float) -> void:
	if _action == "":
		return
	_action_t += delta
	match _action:
		"chest":
			var dir: Vector2 = _aim_dir()
			if _action_t < CHEST_CHARGE:
				_show_charge(1.0 + 1.6 * (_action_t / CHEST_CHARGE))
			elif _action_t < CHEST_CHARGE + CHEST_BEAM_DUR:
				var from: Vector2 = _muzzle(dir)
				var endp: Vector2 = _hit_scan(from, dir, CHEST_RANGE, 0.0)
				_core_node.visible = true
				_core_node.points = PackedVector2Array([_origin(), endp])
				_tick_acc += delta
				while _tick_acc >= CHEST_TICK:
					_tick_acc -= CHEST_TICK
					_hit_scan(from, dir, CHEST_RANGE, DMG_CHEST)
					_spawn_orb(endp, 14.0, Color(0.8, 0.98, 1.0, 0.6), 0.11)
			if _action_t >= CHEST_CHARGE + CHEST_BEAM_DUR + 0.32:
				_action = ""
		"salvo":
			_salvo_t -= delta
			if _salvo_i < SALVO_COUNT and _salvo_t <= 0.0:
				_salvo_t = 0.055
				_launch_rocket(_salvo_i)
				_salvo_i += 1
			if _salvo_i >= SALVO_COUNT and _action_t >= 0.44:
				_action = ""
		"sweep":
			if _action_t >= 0.235 and _action_t <= 0.862:
				var p: float = clampf((_action_t - 0.235) / (0.862 - 0.235), 0.0, 1.0)
				var base: float = _aim_dir().angle()
				var off_ang: float = deg_to_rad(lerpf(-66.0, 66.0, p))
				for i in range(2):
					var sgn: float = 1.0 if i == 0 else -1.0
					var a: float = base + off_ang * sgn
					var d: Vector2 = Vector2(cos(a), sin(a))
					var from2: Vector2 = _muzzle(d)
					var endp2: Vector2 = _sweep_ray(from2, d)
					var nd: Line2D = _sweep_nodes[i]
					nd.visible = true
					nd.points = PackedVector2Array([from2, endp2])
			if _action_t >= 1.65:
				_action = ""
		"fracture":
			var dir2: Vector2 = _aim_dir()
			if _action_t < 0.31:
				_show_charge(1.2 + 2.2 * (_action_t / 0.31))
			elif not _fract_done:
				_fract_done = true
				var from3: Vector2 = _muzzle(dir2)
				var to_hit: Vector2 = from3 + dir2 * FRACTURE_RANGE
				var hit := _cast(from3, to_hit)
				var imp: Vector2 = to_hit
				if not hit.is_empty():
					imp = hit.get("position", to_hit)
				_spawn_tracer(_origin(), imp, FRACT_COL, 14.0)
				_spawn_tracer(_origin(), imp, Color(1.0, 1.0, 1.0, 0.9), 4.0)
				_blast(imp, FRACTURE_RADIUS, DMG_FRACTURE, 420.0, FRACT_COL)
			if _action_t >= 0.64:
				_action = ""
		_:
			_action = ""


func _sweep_ray(from: Vector2, dir: Vector2) -> Vector2:
	var to: Vector2 = from + dir * SWEEP_RANGE
	var hit := _cast(from, to)
	var endp: Vector2 = to
	if not hit.is_empty():
		endp = hit.get("position", to)
		var col = hit.get("collider")
		if _is_enemy_node2d(col):
			if not _sweep_hit:
				_sweep_hit = true
				_damage_target(col as Node, DMG_SWEEP)
	return endp


# ── Rockets (Shoulder Salvo) ─────────────────────────────────────────────────
func _launch_rocket(i: int) -> void:
	var dir: Vector2 = _aim_dir()
	var op: Vector2 = dir.orthogonal()
	var from: Vector2 = _origin() + op * (20.0 if i % 2 == 0 else -20.0) - dir * 8.0
	var vel: Vector2 = dir.rotated(deg_to_rad(-26.0 + 10.4 * float(i))) * 640.0
	var e := _enemy()
	if e != null and _los(_origin(), e.global_position):
		vel = (e.global_position - from).normalized() * 640.0
	var node := Line2D.new()
	node.width = 7.0
	node.default_color = ROCKET_COL
	node.begin_cap_mode = Line2D.LINE_CAP_ROUND
	node.end_cap_mode = Line2D.LINE_CAP_ROUND
	node.material = _add_mat
	node.points = PackedVector2Array([from, from])
	if _fx != null and is_instance_valid(_fx):
		_fx.add_child(node)
	_rockets.append({"pos": from, "vel": vel, "t": 0.0, "node": node})


func _tick_rockets(delta: float) -> void:
	if _rockets.is_empty():
		return
	var e := _enemy()
	var alive: Array = []
	for r in _rockets:
		var pos: Vector2 = r["pos"]
		var vel: Vector2 = r["vel"]
		var node = r.get("node")
		var done: bool = false
		if e != null and is_instance_valid(e) and _los(pos, e.global_position):
			var want: Vector2 = (e.global_position - pos).normalized() * 640.0
			vel = vel.slerp(want, clampf(3.4 * delta, 0.0, 1.0))
		var step: Vector2 = vel * delta
		var hit := _cast(pos, pos + step)
		if not hit.is_empty():
			var hp: Vector2 = hit.get("position", pos + step)
			done = true
			if node != null and is_instance_valid(node):
				node.queue_free()
			_blast(hp, SALVO_AREA, DMG_SALVO, 170.0, ROCKET_COL)
		else:
			pos += step
			r["pos"] = pos
			r["vel"] = vel
			r["t"] = float(r["t"]) + delta
			if float(r["t"]) > 2.6:
				done = true
				if node != null and is_instance_valid(node):
					node.queue_free()
			elif node != null and is_instance_valid(node):
				node.points = PackedVector2Array([pos - vel.normalized() * 16.0, pos])
		if not done:
			alive.append(r)
	_rockets = alive


# ── C4 (T throw / G detonate) ────────────────────────────────────────────────
func _throw_c4() -> void:
	var dir: Vector2 = _aim_dir()
	var node := Polygon2D.new()
	node.color = Color(1.0, 0.36, 0.2)
	node.polygon = _circle_pts(7.0, 12)
	node.material = _add_mat
	if _fx != null and is_instance_valid(_fx):
		_fx.add_child(node)
	_c4 = {"pos": _muzzle(dir), "vel": dir * 830.0, "t": 0.0, "stuck": false, "node": node, "ev": null}


func _tick_c4(delta: float) -> void:
	if _c4.is_empty():
		return
	var node = _c4.get("node")
	var pos: Vector2 = _c4["pos"]
	if not bool(_c4.get("stuck", false)):
		var vel: Vector2 = _c4["vel"]
		var step: Vector2 = vel * delta
		var hit := _cast(pos, pos + step)
		if not hit.is_empty():
			pos = hit.get("position", pos + step)
			var col = hit.get("collider")
			if _is_enemy_node2d(col):
				_c4["ev"] = col
			_c4["stuck"] = true
			_c4["vel"] = Vector2.ZERO
		else:
			pos += step
		_c4["pos"] = pos
	_c4["t"] = float(_c4["t"]) + delta
	var ev = _c4.get("ev")
	if ev != null and is_instance_valid(ev) and ev is Node2D:
		_c4["pos"] = (ev as Node2D).global_position + Vector2(0.0, -22.0)
		pos = _c4["pos"]
	if node != null and is_instance_valid(node):
		node.position = pos
		var pulse: float = absf(sin(_t * 9.0))
		node.scale = Vector2.ONE * (1.0 + 0.4 * pulse)
		node.modulate.a = 0.6 + 0.4 * pulse


func _detonate_c4() -> void:
	if _c4.is_empty():
		return
	var pos: Vector2 = _c4["pos"]
	var node = _c4.get("node")
	if node != null and is_instance_valid(node):
		node.queue_free()
	_c4 = {}
	_blast(pos, BOMB_RADIUS, DMG_BOMB, 380.0, FRACT_COL)


# ── Melee combo ──────────────────────────────────────────────────────────────
func do_melee() -> void:
	_start_melee()


func _start_melee() -> void:
	if _action != "" or slam_diving or _melee_run:
		return
	if _melee_chain_life > 0.0 and _melee_idx < 3:
		_melee_idx += 1
	else:
		_melee_idx = 0
	if _melee_idx == 2 and GameManager and GameManager.is_bound_pressed("p1_up"):
		_melee_idx = 3
	_melee_run = true
	_melee_t = 0.0
	_melee_delivered = false


func _tick_melee(delta: float) -> void:
	if not _melee_run:
		return
	_melee_t += delta
	var idx: int = clampi(_melee_idx, 0, 3)
	var dur: float = float(MELEE_DUR[idx])
	if not _melee_delivered and _melee_t >= dur * 0.48:
		_melee_delivered = true
		_melee_strike(idx)
	if _melee_t >= dur:
		_melee_run = false
		_melee_delivered = false
		_melee_chain_life = 0.94


func _melee_strike(idx: int) -> void:
	var dir: Vector2 = _aim_dir()
	var ang: float = dir.angle()
	_spawn_slash(_origin(), ang, MELEE_REACH + 16.0, CYAN)
	var e := _enemy()
	if e == null or not is_instance_valid(e):
		return
	var to: Vector2 = e.global_position - _origin()
	if to.length() <= MELEE_REACH + 26.0 and to.normalized().dot(dir) > 0.05:
		_damage_target(e, float(MELEE_DMG[idx]), "melee")
		if e is CharacterBody2D:
			(e as CharacterBody2D).velocity += dir * 190.0
		_spawn_orb(e.global_position, 16.0, Color(0.8, 0.97, 1.0, 0.65), 0.14)


# ── Visuals ──────────────────────────────────────────────────────────────────
func _build_visuals() -> void:
	if _built:
		return
	_built = true
	_add_mat = CanvasItemMaterial.new()
	_add_mat.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	_fx = Node2D.new()
	_fx.name = "Aegis2DFX"
	_fx.top_level = true
	_fx.z_index = 20
	add_child(_fx)
	for _i in range(2):
		_beam_nodes.append(_mk_rod(CYAN, 9.0))
	_core_node = _mk_rod(CORE_COL, 22.0)
	for _i in range(2):
		_sweep_nodes.append(_mk_rod(SWEEP_COL, 8.0))
	for _i in range(2):
		_jet_nodes.append(_mk_rod(JET_COL, 15.0))
	_charge_orb = Polygon2D.new()
	_charge_orb.color = Color(0.85, 0.98, 1.0, 0.85)
	_charge_orb.material = _add_mat
	_charge_orb.polygon = _circle_pts(1.0, 20)
	_charge_orb.visible = false
	_fx.add_child(_charge_orb)


func _mk_rod(col: Color, width: float) -> Line2D:
	var l := Line2D.new()
	l.width = width
	l.default_color = col
	l.begin_cap_mode = Line2D.LINE_CAP_ROUND
	l.end_cap_mode = Line2D.LINE_CAP_ROUND
	l.antialiased = true
	l.material = _add_mat
	l.visible = false
	if _fx != null and is_instance_valid(_fx):
		_fx.add_child(l)
	return l


func _show_charge(sc: float) -> void:
	if _charge_orb == null or not is_instance_valid(_charge_orb):
		return
	_charge_orb.visible = true
	_charge_orb.position = _origin()
	_charge_orb.scale = Vector2.ONE * (13.0 * sc)


func _circle_pts(r: float, n: int) -> PackedVector2Array:
	var pts := PackedVector2Array()
	for i in range(n):
		var a: float = TAU * float(i) / float(n)
		pts.append(Vector2(cos(a), sin(a)) * r)
	return pts


func _spawn_tracer(a: Vector2, b: Vector2, col: Color, w: float) -> void:
	if _fx == null or not is_instance_valid(_fx):
		return
	if a.distance_to(b) < 2.0:
		return
	var l := Line2D.new()
	l.width = w
	l.default_color = col
	l.begin_cap_mode = Line2D.LINE_CAP_ROUND
	l.end_cap_mode = Line2D.LINE_CAP_ROUND
	l.material = _add_mat
	l.points = PackedVector2Array([a, b])
	_fx.add_child(l)
	var tw := l.create_tween()
	tw.tween_property(l, "modulate:a", 0.0, 0.13)
	tw.tween_callback(l.queue_free)


func _spawn_orb(pos: Vector2, r: float, col: Color, dur: float) -> void:
	if _fx == null or not is_instance_valid(_fx):
		return
	var p := Polygon2D.new()
	p.color = col
	p.material = _add_mat
	p.polygon = _circle_pts(r, 18)
	p.position = pos
	_fx.add_child(p)
	var tw := p.create_tween()
	tw.set_parallel(true)
	tw.tween_property(p, "scale", Vector2(1.8, 1.8), dur)
	tw.tween_property(p, "modulate:a", 0.0, dur)
	tw.chain().tween_callback(p.queue_free)


func _spawn_ring(pos: Vector2, r: float, col: Color, dur: float) -> void:
	if _fx == null or not is_instance_valid(_fx):
		return
	var l := Line2D.new()
	l.width = 3.0
	l.default_color = col
	l.closed = true
	l.antialiased = true
	l.material = _add_mat
	l.points = _circle_pts(1.0, 32)
	l.position = pos
	l.scale = Vector2(0.15, 0.15)
	_fx.add_child(l)
	var tw := l.create_tween()
	tw.set_parallel(true)
	tw.tween_property(l, "scale", Vector2(r, r), dur).set_ease(Tween.EASE_OUT).set_trans(Tween.TRANS_CUBIC)
	tw.tween_property(l, "modulate:a", 0.0, dur)
	tw.chain().tween_callback(l.queue_free)


func _spawn_slash(pos: Vector2, ang: float, radius: float, col: Color) -> void:
	if _fx == null or not is_instance_valid(_fx):
		return
	var pts := PackedVector2Array()
	for i in range(11):
		var t: float = float(i) / 10.0
		var a: float = ang + lerpf(-0.95, 0.95, t)
		pts.append(pos + Vector2(cos(a), sin(a)) * radius)
	var l := Line2D.new()
	l.width = 6.0
	l.default_color = col
	l.begin_cap_mode = Line2D.LINE_CAP_ROUND
	l.end_cap_mode = Line2D.LINE_CAP_ROUND
	l.material = _add_mat
	l.points = pts
	_fx.add_child(l)
	var tw := l.create_tween()
	tw.tween_property(l, "modulate:a", 0.0, 0.18)
	tw.tween_callback(l.queue_free)
