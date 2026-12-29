extends Node
## AIController.gd — Drives one player slot (Red or Blue) with hard-difficulty AI.
##
## Attach ONE of these to the scene tree (Main.gd adds it after spawning players).
## Set ai_player_id = 1 (Red) or 2 (Blue) and ai_difficulty before _ready().
##
## The AI works in BOTH dimensions:
##   • 3D (State A): Red is the hunter; AI steers toward Blue, strafes, aims & shoots.
##   • 2D (State B): Blue wields the AEGIS 2D attack kit; Red is the unarmed grappler.
##
## Hard difficulty: near-perfect aim with slight intentional spread, minimal reaction delay,
## aggressive flanking, body-hop usage (Blue), grapple usage (Red).

@export var ai_player_id: int = 2          # 1=Red AI, 2=Blue AI
@export var ai_difficulty: int = 2         # 0=Easy, 1=Medium, 2=Hard

# ── State machine ──────────────────────────────────────────────────────────────
enum AIState {
	IDLE,        # waiting / game over
	SEEK,        # moving toward enemy
	STRAFE,      # circling enemy while armed
	EVADE,       # running away (unarmed dimension)
	GRAPPLE,     # P1 using grapple in 2D to escape
	BODY_HOP,    # P2 picking a clone to jump into
}

var _state: int = AIState.IDLE

# ── References (populated in setup()) ─────────────────────────────────────────
var _body_3d: CharacterBody3D   # the AI's 3D body
var _body_2d: CharacterBody2D   # the AI's 2D body
var _enemy_3d: CharacterBody3D  # opponent's 3D body
var _enemy_2d: CharacterBody2D  # opponent's 2D body

# ── Timers and accumulators ────────────────────────────────────────────────────
var _react_timer: float = 0.0    # reaction delay before acting each burst
var _strafe_timer: float = 0.0   # cycles strafe direction
var _strafe_dir: float = 1.0
var _decision_timer: float = 0.0 # re-evaluates state this often
var _grapple_timer: float = 0.0  # 2D grapple debounce
var _body_hop_timer: float = 0.0 # P2 3D body-hop debounce
var _clone_timer: float = 0.0    # P2 3D clone planting debounce
var _plant_lock: float = 0.0   # seconds after a hit during which no clone may be planted
var _tactic_timer: float = 0.0   # small tactical variation timer
var _weapon_commit_timer: float = 0.0 # holds a weapon choice; switching costs 0.3s
var _hurt_timer: float = 0.0     # set when damaged, biases the AI toward cover
var _last_known_health: float = 100.0
var _stuck_2d_timer: float = 0.0 # tracks 2D movement stagnation
var _last_2d_pos: Vector2 = Vector2.ZERO
var _unstick_flank_timer: float = 0.0
var _unstick_flank_dir: float = 1.0

# ── Difficulty tuning tables ───────────────────────────────────────────────────
# Tuned against real weapon stats: the rifle fires every 0.1s for 14 damage, so
# REACT_DELAY is the real rate limiter on AI damage output. Values assume aim
# and movement actually connect — before the input-contract fixes the AI shot
# from the human's camera, so the old near-zero delay/spread was masking a miss.
const REACT_DELAY    := [0.70, 0.34, 0.14]   # seconds before acting
const AIM_SPREAD     := [22.0, 9.0, 3.5]     # degrees of aim randomness
const STRAFE_PERIOD  := [2.0,  1.4, 0.9]     # how often strafe direction flips
const DECISION_RATE  := [0.7,  0.45, 0.22]   # how often AI re-picks a state

# ── Armed 3D fighter (AEGIS enemy AI port) ─────────────────────────────────────
# Behaviour copied from the AEGIS sources and scaled to the 24×24 m CharOfLead
# arena: patrol fighters (incidents.js: pursue → draw → strike / charge → cast →
# recover, side-sine strafing, hover altitude hero.y + 1.5 + 1.07·side) plus the
# invasion flyers (invasion33.js: orbit + bob + timed strike + cooldown window).
const F_STANDOFF    := 6.2      # patrol "standing" range (jet 13.5 at city scale)
const F_HOVER       := 1.5      # patrol jet hover base above the target
const F_HOVER_SWING := 1.07     # patrol hover sway
const F_ORBIT       := 7.2      # invasion bike orbit (~36 m) scaled to this arena
const F_ORBIT_RATE  := 0.65     # invasion bike angular rate
const F_BOB         := 0.55     # invasion altitude bob (11 m at city scale)
const F_MIN_Y       := 1.15
const F_MAX_Y       := 4.55     # inner maze walls are 4 m tall, outer walls 5 m
const F_PACE_NEAR   := 4.4      # patrol pace 4.09 near
const F_PACE_FAR    := 6.6      # patrol pace 5.29 far (arena run speed)
const F_SLOW        := 0.31     # invasion "attacking" speed factor
const F_GRACE       := 0.46     # invasion grace after a landed hit
const F_CRUISE      := 4.75     # altitude over the 4 m maze walls (inner walls top = 4)

# Difficulty: telegraph length, recovery window, attack cadence (1.0 = AEGIS raw).
const F_WINDUP  := [1.55, 1.18, 1.0]
const F_RECOVER := [1.45, 1.18, 1.0]
const F_COOL    := [1.35, 1.14, 1.0]

# Attack table. wind = telegraph (AEGIS draw / charge), hold = deliver window,
# rec = recovery (AEGIS recover), cool = gap before the next attack (AEGIS cool /
# range cooldown). Weapon cooldowns stay the human Iron Man's.
const F_ATTACKS := {
	"melee":    {"wind": 0.34, "hold": 0.62, "rec": 0.63, "cool": 1.42, "label": "MELEE"},
	"kick":     {"wind": 0.44, "hold": 0.62, "rec": 0.95, "cool": 1.42, "label": "KICK"},
	"pulse":    {"wind": 0.42, "hold": 0.56, "rec": 0.50, "cool": 0.45, "label": "PALM REPULSOR"},
	"beam":     {"wind": 0.62, "hold": 1.05, "rec": 0.85, "cool": 2.40, "label": "TWIN REPULSOR BEAM"},
	"jets":     {"wind": 0.50, "hold": 1.30, "rec": 0.80, "cool": 1.30, "label": "FIRE JETS"},
	"chest":    {"wind": 0.55, "hold": 0.30, "rec": 1.05, "cool": 1.60, "label": "CORE BURST"},
	"salvo":    {"wind": 0.50, "hold": 0.30, "rec": 1.15, "cool": 1.80, "label": "SHOULDER SALVO"},
	"sweep":    {"wind": 0.55, "hold": 0.30, "rec": 1.20, "cool": 2.20, "label": "SOLAR SWEEP"},
	"shock":    {"wind": 0.46, "hold": 0.20, "rec": 0.75, "cool": 1.60, "label": "SHOCK WAVE"},
	"fracture": {"wind": 0.72, "hold": 0.24, "rec": 1.00, "cool": 2.00, "label": "FRACTURE"},
	"slam":     {"wind": 0.46, "hold": 0.90, "rec": 1.40, "cool": 1.60, "label": "DIVE SLAM"},
	"ram":      {"wind": 0.34, "hold": 0.90, "rec": 1.40, "cool": 1.40, "label": "BOOST RAM"},
	"bomb":     {"wind": 0.34, "hold": 0.20, "rec": 0.45, "cool": 4.00, "label": "C4 STICKY BOMB"},
}

# ── Virtual input state (read by hooked player scripts each frame) ─────────────
var _virt_move: Vector2 = Vector2.ZERO
var _virt_fire: bool = false
var _virt_jump: bool = false
var _virt_grapple: bool = false
var _virt_walljump: bool = false  # 2D: virtual kick off a wall / ceiling (evade)
var _virt_body_hop: int = 0
var _virt_clone_pos = null
var _virt_mouse_world: Vector2 = Vector2.ZERO  # 2D aim target
var _virt_aim_dir_3d: Vector3 = Vector3.FORWARD # 3D aim direction
var _selected_weapon_3d: int = 1               # legacy preset (unused by the fighter brain)

# ── Armed 3D fighter state (AEGIS enemy AI port) ──────────────────────────────
var _f_state: int = 0            # 0 approach · 1 windup · 2 deliver · 3 recover
var _f_atk: String = ""
var _f_t: float = 0.0
var _f_cool: float = 0.0
var _f_grace: float = 0.0
var _f_seed: float = 0.0
var _f_clock: float = 0.0
var _f_chain: int = 0            # melee combo index (jab / cross / kick)
var _f_air: bool = false
var _f_fly_timer: float = 0.0
var _f_last_enemy_hp: float = 100.0
var _f_wait: float = 0.0         # time spent in approach with nothing to fire
var _f_close: bool = false       # true → press in for melee footwork
var _f_force_air: bool = false   # true → take off for an invasion-style air pass
var _f_air_n: int = 0            # consecutive attacks finished while airborne
var _f_ground_n: int = 0         # consecutive attacks finished on the floor
var _f_recent: Array = []        # last three attacks (rotation, avoids repeats)
var _f_log: Array = []           # probe hook: attack names in order

# Held / one-shot virtual channels for the AEGIS arsenal (armed 3D side)
var _virt_lmb: bool = false
var _virt_rmb: bool = false
var _virt_flame: bool = false
var _virt_press: String = ""
var _virt_melee: bool = false
var _virt_fly: bool = false
var _virt_rise: float = 0.0
var _virt_boost: bool = false
var _virt_upper: bool = false
var _virt_ant: String = ""   # Ant-Man one-shot command for P2: shrink/giant/normal/punch/stomp
var _virt_glue_wall = null   # P2 3D: world position for Blue's Glue Wall (one-shot)
var _glue_cd: float = 0.0

# ── Ant-Man defender brain (AI plays unarmed P2 in 3D) ────────────────────────
const ANT_STOMP_CD := 6.0
const ANT_PUNCH_CD := 1.15
var _ant_think_t: float = 0.0
var _ant_punch_cd: float = 0.0
var _ant_stomp_cd: float = 0.0

# ── Strafe orbit state ─────────────────────────────────────────────────────────
var _orbit_angle: float = 0.0
var _ai_cam_yaw: float = 0.0

# ── Lifecycle ──────────────────────────────────────────────────────────────────
var _enabled: bool = false

# ── Custom Pathfinding (Maze is fixed, simple waypoint graph) ─────────────────
var _astar: AStar2D = AStar2D.new()

# Real maze walls (Main.gd: A (-4,2,-4) 8x4x1, B (0,2,0) 1x4x9, C (4,2,4) 8x4x1),
# widened a touch so pathfinding keeps the fighters off the wall faces.
const MAZE_WALLS = [
	[Vector2(-8.4, -4), Vector2(0.4, -4)],  # A: spans x -8..0 at z -4
	[Vector2(0, -4.9), Vector2(0, 4.9)],    # B: spans z -4.5..4.5 at x 0
	[Vector2(-0.4, 4), Vector2(8.4, 4)]     # C: spans x 0..8 at z 4
]

# ── Public API (N-player: any assigned bot PID 1..32 on the authority) ────────
func _is_blue_ai() -> bool:
	return (ai_player_id % 2) == 0


func _is_red_ai() -> bool:
	return (ai_player_id % 2) == 1


func _enemy_pid() -> int:
	if ai_player_id == 1: return 2
	if ai_player_id == 2: return 1
	var best := 0
	var best_dist := INF
	if _body_3d == null or not is_instance_valid(_body_3d):
		return (2 if _is_red_ai() else 1)
	for entry in NetworkManager.get_roster():
		var pid := int(entry.get("pid", 0))
		if pid <= 0 or pid == ai_player_id or (pid % 2) == (ai_player_id % 2):
			continue
		if is_instance_valid(GameManager) and GameManager.get_health(pid) <= 0.0:
			continue
		var e3 = get_tree().get_first_node_in_group("p%d_body_3d" % pid)
		if e3 == null or not (e3 is Node3D):
			continue
		var d: float = (e3 as Node3D).global_position.distance_to((_body_3d as Node3D).global_position)
		if d < best_dist:
			best_dist = d
			best = pid
	return best if best > 0 else (2 if _is_red_ai() else 1)


func _refresh_enemy_targets() -> void:
	if ai_player_id <= 2 or not is_instance_valid(get_tree()):
		return
	var pid := _enemy_pid()
	if pid <= 0:
		return
	var cur = _enemy_3d if GameManager.is_3d_mode else _enemy_2d
	if is_instance_valid(cur) and int(cur.get("player_id")) == pid:
		return
	var e3 = get_tree().get_first_node_in_group("p%d_body_3d" % pid)
	var e2 = get_tree().get_first_node_in_group("p%d_body_2d" % pid)
	if is_instance_valid(e3): _enemy_3d = e3 as CharacterBody3D
	if is_instance_valid(e2): _enemy_2d = e2 as CharacterBody2D


## Called by Main after spawning players.
func setup(body3d: CharacterBody3D, body2d: CharacterBody2D,
		enemy3d: CharacterBody3D, enemy2d: CharacterBody2D) -> void:
	_body_3d  = body3d
	_body_2d  = body2d
	_enemy_3d = enemy3d
	_enemy_2d = enemy2d
	_strafe_dir  = 1.0 if randf() > 0.5 else -1.0
	_orbit_angle = randf() * TAU
	_f_seed      = randf() * TAU
	_f_clock     = 0.0
	_f_state     = 0
	_f_atk       = ""
	_f_t         = 0.0
	_f_cool      = 0.6
	_f_grace     = 0.0
	_f_chain     = 0
	_f_wait      = 0.0
	_f_close     = false
	_f_force_air = false
	_f_air_n     = 0
	_f_ground_n  = 0
	_f_recent.clear()
	_clone_timer = 5.0
	_glue_cd = 2.0
	_plant_lock  = 0.0
	_hurt_timer  = 0.0
	_enabled  = true
	_state    = AIState.SEEK
	_init_nav()
	if is_instance_valid(_body_2d):
		if _tactical_graph_2d == null:
			var graph_script := load("res://Scripts/TacticalGraph2D.gd") as GDScript
			if graph_script:
				_tactical_graph_2d = graph_script.new()
		if _tactical_graph_2d != null:
			_tactical_graph_2d.call("build_graph", _body_2d.get_world_2d().direct_space_state)
	if is_instance_valid(GameManager) and not GameManager.health_changed.is_connected(_on_health_changed):
		GameManager.health_changed.connect(_on_health_changed)
	if is_instance_valid(GameManager):
		_last_known_health = float(GameManager.get_health(ai_player_id))


func _on_health_changed(pid: int, current: float, _maximum: float) -> void:
	# Taking fire is the cue to break contact and use cover, rather than
	# discovering the damage several polls later.
	if pid != ai_player_id:
		return
	if current < _last_known_health:
		_hurt_timer = 2.5
		_plant_lock = 8.0
		_decision_timer = 0.0
	_last_known_health = current


func get_virtual_input_2d() -> Dictionary:
	return {
		"move":        _virt_move,
		"fire":        _virt_fire,
		"jump":        _virt_jump,
		"grapple":     _virt_grapple,
		"wall_jump":   _virt_walljump,
		"mouse_world": _virt_mouse_world,
	}


func get_virtual_input_3d() -> Dictionary:
	var fire: bool = _virt_lmb or _virt_rmb or _virt_flame or _virt_press != "" or _virt_melee
	return {
		"move":    _virt_move,
		"fire":    fire,
		"jump":    _virt_jump,
		"weapon":  -1,
		"aim_dir": _virt_aim_dir_3d,
		"cam_yaw": _ai_cam_yaw,
		"body_hop": _virt_body_hop,
		"implant_clone": _virt_clone_pos,
		# AEGIS arsenal channels (armed 3D fighter)
		"lmb":     _virt_lmb,
		"rmb":     _virt_rmb,
		"flame":   _virt_flame,
		"press":   _virt_press,
		"melee":   _virt_melee,
		"upper":   _virt_upper,
		"fly":     _virt_fly,
		"rise":    _virt_rise,
		"boost":   _virt_boost,
		"ant":     _virt_ant,
		"glue_wall": _virt_glue_wall,
	}


func replace_body_3d(new_body: CharacterBody3D) -> void:
	# Called by Player3D after a successful Blue body-hop. Without this, the AI
	# would keep issuing input to the abandoned idle body.
	_body_3d = new_body


func ack_oneshot_3d() -> void:
	# The brain ticks in _process (render rate) but bodies act in
	# _physics_process (fixed 60Hz), so a single command can be read twice on a
	# dropped frame. The consumer acks to guarantee exactly-once.
	_virt_clone_pos = null
	_virt_glue_wall = null
	_virt_body_hop = 0
	_virt_press = ""
	_virt_melee = false
	_virt_fly = false
	_virt_upper = false
	_virt_ant = ""


## Freeze every virtual input channel — called whenever the AI or its
## target is dead/respawning so no stale movement bleeds into the next round.
func _zero_virtual_inputs() -> void:
	_virt_move        = Vector2.ZERO
	_virt_fire        = false
	_virt_jump        = false
	_virt_grapple     = false
	_virt_walljump    = false
	_virt_body_hop    = 0
	_virt_clone_pos   = null
	_virt_glue_wall  = null
	_virt_lmb         = false
	_virt_rmb         = false
	_virt_flame       = false
	_virt_press       = ""
	_virt_melee       = false
	_virt_fly         = false
	_virt_rise        = 0.0
	_virt_boost       = false
	_virt_upper       = false
	_virt_ant         = ""
	_virt_mouse_world = _virt_mouse_world  # keep aim point stable (cosmetic)


# ── Process ────────────────────────────────────────────────────────────────────
func _process(delta: float) -> void:
	var __pt := Time.get_ticks_usec()
	_process_prof(delta)
	GameManager.prof_add("ai", __pt)


func _process_prof(delta: float) -> void:
	if NetworkManager and NetworkManager.is_online and not NetworkManager.is_server_authority():
		return
	if not _enabled:
		return
	if not is_instance_valid(GameManager):
		return

	_react_timer    -= delta
	_strafe_timer   -= delta
	_decision_timer -= delta
	_grapple_timer   = maxf(_grapple_timer - delta, 0.0)
	_body_hop_timer  = maxf(_body_hop_timer - delta, 0.0)
	_clone_timer     = maxf(_clone_timer - delta, 0.0)
	_glue_cd         = maxf(_glue_cd - delta, 0.0)
	_tactic_timer    = maxf(_tactic_timer - delta, 0.0)
	_weapon_commit_timer = maxf(_weapon_commit_timer - delta, 0.0)
	_hurt_timer      = maxf(_hurt_timer - delta, 0.0)
	_plant_lock      = maxf(_plant_lock - delta, 0.0)
	_unstick_flank_timer = maxf(_unstick_flank_timer - delta, 0.0)

	# ── 2D Stuck Detection (Unsticking Logic) ─────────────────────────────
	if not GameManager.is_3d_mode and is_instance_valid(_body_2d):
		var pos_2d := _body_2d.global_position
		# Rate-based (was a flat 3 px/frame, which flagged every slow climb as
		# "stuck" and never flagged a body wedged in a corner at high fps).
		if pos_2d.distance_to(_last_2d_pos) < 30.0 * delta:
			_stuck_2d_timer += delta
		else:
			_stuck_2d_timer = 0.0
		_last_2d_pos = pos_2d

		if _stuck_2d_timer > 0.22:
			_unstick_flank_timer = 0.55
			_unstick_flank_dir = -signf(_virt_move.x) if _virt_move.x != 0.0 else -_strafe_dir
			if _unstick_flank_dir == 0.0: _unstick_flank_dir = 1.0
			_stuck_2d_timer = 0.0
			# A stuck AI must never stay locked inside a traversal macro.
			if _traversal_executor_2d != null and _traversal_executor_2d.call("is_active"):
				_abort_macro_2d()
				_replan_timer_2d = 0.0
				_current_node_score = -999999.0

	# Reset per-frame channels. Held channels (move, lmb, rmb, flame, rise,
	# boost) are rewritten by the brain every tick; one-shots (press, melee,
	# fly, upper, clone, hop) stay latched until the body acks them, so a
	# dropped frame can never swallow an attack command.
	_virt_fire  = false
	_virt_jump  = false
	_virt_grapple = false
	_virt_walljump = false
	_virt_body_hop = 0
	_virt_clone_pos = null
	_virt_move = Vector2.ZERO
	_virt_lmb = false
	_virt_rmb = false
	_virt_flame = false
	_virt_rise = 0.0
	_virt_boost = false

	_refresh_enemy_targets()
	if GameManager.is_3d_mode:
		_tick_3d(delta)
	else:
		_tick_2d(delta)


func _init_nav() -> void:
	_astar.clear()
	# Topological graph nodes representing key intersections, shelf edges, and corridor corners
	var nodes := [
		Vector2(-12.0, -8.0), Vector2(-6.0, -8.0), Vector2(0.5, -8.0),   # Top shelf row
		Vector2(-12.0, -5.5), Vector2(-6.0, -5.5), Vector2(1.0, -4.6),   # Mid-upper row (north of A)
		Vector2(-1.0, 0.0),   Vector2(1.0, 0.0),                         # Central wall bend
		Vector2(-1.0, 4.5),   Vector2(6.0, 5.6),   Vector2(12.0, 5.6),   # Mid-lower row (south of C)
		Vector2(-12.0, 8.0),  Vector2(0.0, 8.0),    Vector2(12.0, 8.0)   # Floor row
	]
	for i in nodes.size():
		_astar.add_point(i, nodes[i])
	for i in nodes.size():
		for j in range(i + 1, nodes.size()):
			if _is_path_clear(nodes[i], nodes[j]):
				var weight: float = nodes[i].distance_to(nodes[j])
				_astar.connect_points(i, j, true)

func _is_path_clear(from: Vector2, to: Vector2) -> bool:
	for w in MAZE_WALLS:
		if Geometry2D.segment_intersects_segment(from, to, w[0], w[1]) != null:
			return false
	return true

func _get_nav_dir(self_pos: Vector2, target_pos: Vector2) -> Vector2:
	if _is_path_clear(self_pos, target_pos):
		return (target_pos - self_pos).normalized()
		
	var id_s := 1000
	var id_t := 1001
	_astar.add_point(id_s, self_pos)
	_astar.add_point(id_t, target_pos)
	
	for i in _astar.get_point_ids():
		if i == id_s or i == id_t: continue
		var p_pos := _astar.get_point_position(i)
		if _is_path_clear(self_pos, p_pos):
			_astar.connect_points(id_s, i)
		if _is_path_clear(target_pos, p_pos):
			_astar.connect_points(id_t, i)
			
	var path := _astar.get_point_path(id_s, id_t)
	var dir := (target_pos - self_pos).normalized()
	if path.size() > 1:
		dir = (path[1] - self_pos).normalized()
		
	_astar.remove_point(id_s)
	_astar.remove_point(id_t)
	return dir

const MAZE_WALL_BOXES_2D: Array[Rect2] = [
	Rect2(Vector2(-256.0, -144.0), Vector2(256.0, 32.0)),  # Wall A
	Rect2(Vector2(-16.0, -144.0), Vector2(32.0, 288.0)),   # Wall B
	Rect2(Vector2(0.0, 112.0), Vector2(256.0, 32.0)),      # Wall C
	Rect2(Vector2(-416.0, -416.0), Vector2(832.0, 32.0)),  # Outer north
	Rect2(Vector2(-416.0, 384.0), Vector2(832.0, 32.0)),   # Outer south
	Rect2(Vector2(-416.0, -384.0), Vector2(32.0, 768.0)),  # Outer west
	Rect2(Vector2(384.0, -384.0), Vector2(32.0, 768.0))    # Outer east
]

func _is_path_clear_2d(from_2d: Vector2, to_2d: Vector2) -> bool:
	for box: Rect2 in MAZE_WALL_BOXES_2D:
		if _segment_intersects_rect(from_2d, to_2d, box):
			return false

	if is_instance_valid(_body_2d):
		var space := _body_2d.get_world_2d().direct_space_state
		var query := PhysicsRayQueryParameters2D.create(from_2d, to_2d)
		query.exclude = [_body_2d.get_rid()]
		if is_instance_valid(_enemy_2d):
			query.exclude.append(_enemy_2d.get_rid())
		query.collision_mask = 1
		var hit := space.intersect_ray(query)
		if not hit.is_empty():
			return false

	return true

func _segment_intersects_rect(p1: Vector2, p2: Vector2, rect: Rect2) -> bool:
	var r_top: Vector2    = rect.position
	var r_bottom: Vector2 = rect.position + rect.size
	var r_right: Vector2  = Vector2(r_bottom.x, r_top.y)
	var r_left: Vector2   = Vector2(r_top.x, r_bottom.y)

	if Geometry2D.segment_intersects_segment(p1, p2, r_top, r_right) != null: return true
	if Geometry2D.segment_intersects_segment(p1, p2, r_right, r_bottom) != null: return true
	if Geometry2D.segment_intersects_segment(p1, p2, r_bottom, r_left) != null: return true
	if Geometry2D.segment_intersects_segment(p1, p2, r_left, r_top) != null: return true

	return false


var _tactical_graph_2d: RefCounted = null
var _tactical_path_2d: Array[Vector2] = []
var _target_attack_node_id: int = -1
var _replan_timer_2d: float = 0.0
var _last_target_enemy_pos: Vector2 = Vector2.ZERO
var _last_los_state: bool = false
var _path_age_2d: float = 0.0      # seconds since last path was computed
var _active_goal_2d: int = -1      # last GOAP goal chosen
var _current_node_score: float = -999999.0  # score of the incumbent tactical node
var _traversal_executor_2d: RefCounted = null
var _traversal_edges_2d: Array[Dictionary] = []
var _macro_log_t: float = 0.0
var _macro_log_vec: Vector2 = Vector2.ZERO

func _get_nav_dir_2d(self_pos: Vector2, target_pos: Vector2) -> Vector2:
	if _is_path_clear_2d(self_pos, target_pos):
		# Target is in direct reach: a still-running traversal macro must be
		# abandoned HERE. This early return never ticks the executor, so an
		# active macro stayed "active" forever and the exclusive lockout in
		# _tick_2d froze the brain — the AI then only walked straight into the
		# enemy and spam-jumped (the 2D "Red hugs you and stops" bug).
		_abort_macro_2d()
		if is_instance_valid(_body_2d):
			# Only a wall-mounted body (or one on the ceiling) pushes off —
			# merely brushing a wall while standing on the floor must not fire
			# an endless jump request.
			if _is_wall_mounted_2d() or _body_2d.is_on_ceiling():
				_virt_jump = true # Push off wall/ceiling into open air!
		return (target_pos - self_pos).normalized()

	# ── TraversalExecutor2D: Data-driven event-based macro execution ───────
	if _target_attack_node_id != -1 and _tactical_graph_2d != null:
		var target_node_pos: Vector2 = _tactical_graph_2d.call("get_node_pos", _target_attack_node_id)
		if self_pos.distance_to(target_node_pos) < 35.0:
			_traversal_edges_2d.clear()
			_tactical_path_2d.clear()
			if _traversal_executor_2d != null and _traversal_executor_2d.call("is_active"):
				_traversal_executor_2d.call("cancel")
			return Vector2.ZERO

	if _traversal_edges_2d.is_empty() and _tactical_graph_2d != null and _target_attack_node_id != -1:
		var space := _body_2d.get_world_2d().direct_space_state
		var edges_res = _tactical_graph_2d.call("get_traversal_edges", self_pos, _target_attack_node_id, space)
		if edges_res is Array and not edges_res.is_empty():
			_traversal_edges_2d = edges_res
			if _traversal_executor_2d != null:
				_traversal_executor_2d.call("start_edge", _traversal_edges_2d[0], self_pos)

	if not _traversal_edges_2d.is_empty() and _traversal_executor_2d != null:
		var exec_res: Dictionary = _traversal_executor_2d.call("tick", get_process_delta_time(), _body_2d, self_pos)
		if exec_res.get("jump", false):
			_virt_jump = true
		if exec_res.get("grapple", false):
			_virt_grapple = true

		if exec_res.get("failed", false):
			var nav_tag := "RED 2D AI NAV" if ai_player_id == 1 else "BLUE 2D AI NAV"
			print("[%s] ► Traversal FAILED! Forcing recovery replan." % nav_tag)
			_traversal_edges_2d.clear()
			_tactical_path_2d.clear()
			_current_node_score = -999999.0
			_replan_timer_2d = 0.0
		elif exec_res.get("completed", false):
			_traversal_edges_2d.pop_front()
			if not _traversal_edges_2d.is_empty():
				_traversal_executor_2d.call("start_edge", _traversal_edges_2d[0], self_pos)
				exec_res = _traversal_executor_2d.call("tick", 0.0, _body_2d, self_pos)
			else:
				return Vector2.ZERO

		var move_vec: Vector2 = exec_res.get("move", Vector2.ZERO)
		if move_vec.length_squared() > 0.01:
			var nav_tag := "RED 2D AI NAV" if ai_player_id == 1 else "BLUE 2D AI NAV"
			# Throttled: this used to print every physics frame and flood the log.
			_macro_log_t += get_process_delta_time()
			if _macro_log_vec.distance_to(move_vec) > 0.05 or _macro_log_t > 0.5:
				_macro_log_t = 0.0
				_macro_log_vec = move_vec
				print("[%s] Traversal Macro | Move: %s | Jump: %s" % [nav_tag, move_vec, _virt_jump])
			return move_vec.normalized()

	# Fallback: Spatial graph pathfinding if traversal edges empty
	if not _tactical_path_2d.is_empty():
		var waypoint: Vector2 = _tactical_path_2d[0]

		# ── Waypoint arrival: axis-separated thresholds ──────────────────────
		var on_wall := is_instance_valid(_body_2d) and _body_2d.is_on_wall()
		var arrived := false
		if on_wall:
			arrived = absf(waypoint.x - self_pos.x) < 30.0 and absf(waypoint.y - self_pos.y) < 55.0
		else:
			arrived = self_pos.distance_to(waypoint) < 40.0

		if arrived:
			_tactical_path_2d.pop_front()
			if not _tactical_path_2d.is_empty():
				waypoint = _tactical_path_2d[0]

		var way_dir := (waypoint - self_pos).normalized()
		if is_instance_valid(_body_2d):
			if _body_2d.is_on_wall():
				var on_corner_ceiling := _body_2d.is_on_ceiling()
				var is_stuck := _stuck_2d_timer > 0.1 or _unstick_flank_timer > 0.0
				var x_offset := absf(waypoint.x - self_pos.x)

				var space := _body_2d.get_world_2d().direct_space_state
				var overhead_blocked := false
				if space and waypoint.y < self_pos.y:
					var ray_q := PhysicsRayQueryParameters2D.create(self_pos, self_pos + Vector2(0, -35.0))
					ray_q.collision_mask = 1
					ray_q.exclude = [_body_2d.get_rid()]
					overhead_blocked = not space.intersect_ray(ray_q).is_empty()

				if x_offset > 16.0 or on_corner_ceiling or overhead_blocked or is_stuck:
					_virt_jump = true
				else:
					way_dir.y = signf(waypoint.y - self_pos.y)
					way_dir.x = 0.0
			elif _body_2d.is_on_ceiling():
				if waypoint.y > self_pos.y + 20.0 or _stuck_2d_timer > 0.1:
					_virt_jump = true
			elif absf(waypoint.x - self_pos.x) < 35.0 and waypoint.y < self_pos.y - 30.0 and _body_2d.is_on_floor():
				_virt_jump = true
		var nav_tag := "RED 2D AI NAV" if ai_player_id == 1 else "BLUE 2D AI NAV"
		_macro_log_t += get_process_delta_time()
		if _macro_log_t > 0.5:
			_macro_log_t = 0.0
			print("[%s] Self: %s | Waypoint: %s | WayDir: %s | Jump: %s" % [nav_tag, self_pos, waypoint, way_dir, _virt_jump])
		return way_dir

	var shelf_route_x := _find_best_2d_shelf_route(self_pos, target_pos)
	var route_dir := Vector2(shelf_route_x, 0.0)
	if is_instance_valid(_body_2d) and _body_2d.is_on_wall():
		route_dir = Vector2(-shelf_route_x, -1.0).normalized()
		_virt_jump = true
	return route_dir.normalized()

# ══════════════════════════════════════════════════════════════════════════════
# 3-D BRAIN  (State A — Red is hunter)
# ══════════════════════════════════════════════════════════════════════════════
func _tick_3d(delta: float) -> void:
	if not is_instance_valid(_body_3d) or not is_instance_valid(_enemy_3d):
		return
	if _body_3d.get("_is_dead") or _enemy_3d.get("_is_dead"):
		_zero_virtual_inputs()
		return

	var is_ai_armed: bool = GameManager.is_armed(ai_player_id) if is_instance_valid(GameManager) else (ai_player_id == 1)
	if is_ai_armed:
		# Armed 3D attacker: AEGIS enemy fighter brain (patrol + flyer mix).
		_tick_fighter_3d(delta)
		return

	var self_pos: Vector3  = _body_3d.global_position
	var enemy_pos: Vector3 = _enemy_3d.global_position
	var to_enemy: Vector3  = enemy_pos - self_pos
	var dist: float        = to_enemy.length()

	# ── Unarmed defender (P2 in 3D): evade / body-hop, AEGIS shield kit ───────
	if _decision_timer <= 0.0:
		_decision_timer = DECISION_RATE[ai_difficulty]
		_state = AIState.BODY_HOP if _should_body_hop_3d(dist) else AIState.EVADE

	if _strafe_timer <= 0.0:
		_strafe_timer = STRAFE_PERIOD[ai_difficulty]
		_strafe_dir   = -_strafe_dir

	if _state == AIState.BODY_HOP:
		_ai_3d_evade(to_enemy)
		_ai_3d_body_hop()
	else:
		_ai_3d_evade(to_enemy)

	# AI defender (P2 in 3D) uses the AEGIS shield kit: field on approach, guard up close.
	if _is_blue_ai():
		_update_shield_3d(dist)
		_update_glue_3d(dist, to_enemy)
		_update_antman_3d(delta, dist, to_enemy)


## Blue (AI, 3D): throws up a Glue Wall between himself and Iron Man when Red
## is close / has line of sight and is pressing the attack.
func _update_glue_3d(dist: float, to_enemy: Vector3) -> void:
	if not _is_blue_ai() or GameManager.is_armed(ai_player_id) or _glue_cd > 0.0:
		return
	if _body_3d == null or not is_instance_valid(_body_3d):
		return
	if dist > 14.0 or not _has_line_of_sight_3d():
		return
	if _hurt_timer <= 0.0 and dist > 9.0:
		return
	var dir := Vector3(to_enemy.x, 0.0, to_enemy.z)
	if dir.length_squared() < 0.01:
		return
	dir = dir.normalized()
	var at: Vector3 = _body_3d.global_position + dir * clampf(dist * 0.45, 2.2, 4.5)
	_virt_glue_wall = at
	_glue_cd = 5.0


func _update_shield_3d(dist: float) -> void:
	if _body_3d == null or not is_instance_valid(_body_3d):
		return
	var sh = _body_3d.get("_shield")
	if sh == null or not is_instance_valid(sh):
		return
	var threatened: bool = dist < 16.0 and _has_line_of_sight_3d()
	if threatened and float(sh.get("field_cd")) <= 0.0 and float(sh.get("field_t")) <= 0.0:
		sh.call("try_field")
	sh.call("set_guard", threatened and dist < 9.0 and float(sh.get("field_t")) <= 0.0)


## Ant-Man brain for the AI defender (P2 in 3D): shrink to evade when far /
## under cover / hurt, grow giant at brawling range, then punch and pym-stomp.
func _update_antman_3d(delta: float, dist: float, to_enemy: Vector3) -> void:
	if _body_3d == null or not is_instance_valid(_body_3d):
		return
	var ant = _body_3d.get("_ant")
	if ant == null or not is_instance_valid(ant):
		return
	if GameManager.is_armed(2) or not GameManager.is_3d_mode:
		return
	_ant_punch_cd = maxf(0.0, _ant_punch_cd - delta)
	_ant_stomp_cd = maxf(0.0, _ant_stomp_cd - delta)
	_ant_think_t = maxf(0.0, _ant_think_t - delta)
	var diff: int = clampi(ai_difficulty, 0, 2)
	var cur: String = String(ant.get("size_name"))
	var los: bool = _has_line_of_sight_3d()
	var low: bool = _health_ratio(2) < 0.45 or _hurt_timer > 0.9
	if _ant_think_t <= 0.0:
		_ant_think_t = [2.4, 1.7, 1.15][diff]
		var want: String = "shrink"
		if not low and los and dist <= 5.5:
			want = "giant"          # close and clear: grow and brawl
		else:
			want = "shrink"         # hurt / far / hidden: tiny, fast, evasive
		if want != cur and _virt_ant == "":
			_virt_ant = want
	# One command per tick: a pending command stays latched until the body acks it,
	# so never overwrite it (that used to swap a pending "giant" for a tiny stomp).
	if _virt_ant == "":
		if cur == "giant" and los and dist <= 4.6 and _ant_stomp_cd <= 0.0 and bool(ant.call("on_floor")):
			_virt_ant = "stomp"
			_ant_stomp_cd = ANT_STOMP_CD * [1.4, 1.15, 1.0][diff]
		elif cur == "giant" and los and dist <= 4.0 and _ant_punch_cd <= 0.0:
			_virt_ant = "punch"
			_ant_punch_cd = ANT_PUNCH_CD * [1.45, 1.2, 1.0][diff]
		elif cur == "tiny" and los and dist <= 1.6 and _ant_punch_cd <= 0.0:
			# Point-blank ant sting while slipping past the target.
			_virt_ant = "punch"
			_ant_punch_cd = ANT_PUNCH_CD * [1.6, 1.3, 1.1][diff]
	var flat_vec := Vector2(to_enemy.x, to_enemy.z)
	var flat: float = flat_vec.length()
	if not low:
		# Hunt: close in (maze-aware) instead of only backing away. Giant marches,
		# tiny scurries at 1.5x speed.
		var self_pos: Vector3 = _body_3d.global_position
		var goal: Vector3 = _enemy_3d.global_position if is_instance_valid(_enemy_3d) else self_pos
		var hold: float = 2.1 if cur == "giant" else 1.2
		if flat > hold:
			var nav_dir := _get_nav_dir(Vector2(self_pos.x, self_pos.z), Vector2(goal.x, goal.z))
			_virt_move = nav_dir
			_ai_cam_yaw = atan2(nav_dir.x, nav_dir.y)
		elif cur == "tiny" and flat > 0.05:
			# Tiny hit-and-run: slip around the target's flank, out of the fist line.
			var side := Vector2(-flat_vec.y, flat_vec.x)
			if side.length_squared() > 0.001:
				_virt_move = side.normalized()
				_ai_cam_yaw = atan2(_virt_move.x, _virt_move.y)


# ══════════════════════════════════════════════════════════════════════════════
# ARMED 3D FIGHTER — AEGIS enemy AI port
#   patrol fighters (incidents.js): pursue → draw (telegraph) → strike (lunge) /
#   charge → cast → recover, side-sine strafing, hover altitude;
#   invasion flyers (invasion33.js): orbit + altitude bob + timed strike + cool.
#   Weapons: the full Iron Man arsenal with the human's own cooldowns.
# ══════════════════════════════════════════════════════════════════════════════
func _tick_fighter_3d(delta: float) -> void:
	if not is_instance_valid(_body_3d) or not is_instance_valid(_enemy_3d):
		_zero_virtual_inputs()
		return
	var self_pos: Vector3  = _body_3d.global_position
	var enemy_pos: Vector3 = _enemy_3d.global_position
	var to_enemy: Vector3  = enemy_pos - self_pos
	var flat_vec := Vector2(to_enemy.x, to_enemy.z)
	var flat: float        = flat_vec.length()
	var los: bool          = _has_line_of_sight_3d()
	var wpn = _body_3d.get("_weapon")
	var diff: int = clampi(ai_difficulty, 0, 2)
	_f_clock += delta
	_f_cool = maxf(0.0, _f_cool - delta)
	_f_grace = maxf(0.0, _f_grace - delta)
	_f_fly_timer = maxf(0.0, _f_fly_timer - delta)

	# Invasion grace: a landed hit opens 0.46 s before the next one can start.
	var enemy_id: int = _enemy_pid()
	var enemy_hp: float = float(GameManager.get_health(enemy_id)) if is_instance_valid(GameManager) else 100.0
	if enemy_hp < _f_last_enemy_hp - 0.05:
		_f_grace = F_GRACE
	_f_last_enemy_hp = enemy_hp

	if wpn == null or not is_instance_valid(wpn):
		return

	# Aim: chest to chest with the difficulty spread table.
	_f_aim(enemy_pos, self_pos)

	# Hybrid air / ground choice: fly like an invasion flyer when far or when the
	# target is airborne; drop into patrol-fighter footwork when closing for melee.
	var want_air: bool = _f_air
	if _f_state == 0 or _f_state == 3:
		if _f_force_air:
			want_air = true
		elif flat > F_STANDOFF + 1.6 or to_enemy.y > 1.4 or bool(_enemy_3d.get("_flying")):
			want_air = true
		elif flat < 3.9 and los and (_f_close or _f_state == 3):
			want_air = false
	elif _f_atk == "slam" or _f_atk == "ram" or _f_atk == "beam":
		want_air = true
	_f_set_air(want_air)

	match _f_state:
		1:  # WINDUP — AEGIS draw / charge telegraph
			_f_t += delta
			if (_f_atk == "melee" or _f_atk == "kick") and los and not bool(_body_3d.get("_flying")):
				# Patrol draw: step in while winding up so the strike connects.
				var step_in: float = clampf((flat - 1.5) * 3.2, 0.0, 4.2)
				_virt_move = (flat_vec / maxf(flat, 0.001) * step_in) / 4.5
				_virt_boost = false
				_virt_rise = 0.0
			else:
				_f_steer(self_pos, enemy_pos, flat_vec, flat, los, F_SLOW)
			if _f_t >= float(F_ATTACKS[_f_atk]["wind"]) * F_WINDUP[diff]:
				_f_t = 0.0
				_f_state = 2
				_f_trigger(wpn)
		2:  # DELIVER — AEGIS strike / cast
			_f_t += delta
			_f_deliver(delta, wpn, self_pos, enemy_pos, flat_vec, flat, los)
			if _f_t >= float(F_ATTACKS[_f_atk]["hold"]):
				_f_finish(wpn, diff)
		3:  # RECOVER — AEGIS recover + cool window
			_f_t += delta
			_f_steer(self_pos, enemy_pos, flat_vec, flat, los, 0.86)
			if _f_t >= float(F_ATTACKS[_f_atk]["rec"]) * F_RECOVER[diff]:
				_f_t = 0.0
				_f_state = 0
				_f_atk = ""
		_:  # APPROACH — AEGIS pursue
			_f_steer(self_pos, enemy_pos, flat_vec, flat, los, 1.0)
			if _f_cool <= 0.0 and _f_grace <= 0.0:
				var pick: String = _f_choose(wpn, flat, to_enemy.y, los)
				if pick != "":
					_f_begin(pick, wpn)
				elif los:
					# Everything is on cooldown: press in for patrol melee footwork.
					_f_wait += delta
					if _f_wait > 0.9:
						_f_close = true
			else:
				_f_wait = 0.0


func _f_set_air(want: bool) -> void:
	_f_air = want
	var flying: bool = bool(_body_3d.get("_flying"))
	if want != flying and _f_fly_timer <= 0.0 and _f_state != 2 and not _f_diving():
		_virt_fly = true
		_f_fly_timer = 0.5


func _f_diving() -> bool:
	var wpn = _body_3d.get("_weapon")
	return wpn != null and is_instance_valid(wpn) and bool(wpn.get("slam_diving"))


func _f_aim(enemy_pos: Vector3, self_pos: Vector3) -> void:
	var from: Vector3 = self_pos + Vector3.UP * 1.2
	var to: Vector3   = enemy_pos + Vector3.UP * 0.95
	var dir: Vector3  = to - from
	if dir.length_squared() < 0.0001:
		return
	dir = dir.normalized()
	var spread: float = deg_to_rad(AIM_SPREAD[clampi(ai_difficulty, 0, 2)])
	dir = dir.rotated(Vector3.UP,    randf_range(-spread, spread) * 0.4)
	dir = dir.rotated(Vector3.RIGHT, randf_range(-spread, spread) * 0.25)
	_virt_aim_dir_3d = dir.normalized()
	var flat_aim := Vector2(to.x - from.x, to.z - from.z)
	if flat_aim.length_squared() > 0.0001:
		_ai_cam_yaw = atan2(flat_aim.x, flat_aim.y)


func _f_steer(self_pos: Vector3, enemy_pos: Vector3, flat_vec: Vector2, flat: float, los: bool, slow: float) -> void:
	if bool(_body_3d.get("_flying")):
		_f_steer_air(self_pos, enemy_pos, los, slow)
	else:
		_f_steer_ground(self_pos, flat_vec, flat, los, slow)


## True when a point on the arena floor is within clearance of a maze wall.
func _f_near_wall(p: Vector2, clearance: float = 1.0) -> bool:
	for w in MAZE_WALLS:
		var c: Vector2 = Geometry2D.get_closest_point_to_segment(p, w[0], w[1])
		if c.distance_to(p) < clearance:
			return true
	return false


func _f_steer_ground(self_pos: Vector3, flat_vec: Vector2, flat: float, los: bool, slow: float) -> void:
	var step: Vector2
	if not los and flat > 2.6:
		# Patrol "blocked → flank": the maze waypoint graph does the flanking.
		step = _get_nav_dir(Vector2(self_pos.x, self_pos.z),
			Vector2(_enemy_3d.global_position.x, _enemy_3d.global_position.z))
	else:
		var dirv: Vector2 = flat_vec / maxf(flat, 0.001)
		var side: float = sin(_f_seed + _f_clock * 1.63)
		var standing: float = F_STANDOFF if (_f_atk != "" or _f_cool > 0.3) else 2.2
		var pace: float = F_PACE_NEAR if flat < 9.5 else F_PACE_FAR
		var speed: float = clampf((flat - standing) * 2.12, -2.62, pace)
		var strafe: float = 1.22 * side * (0.37 if flat < 2.85 else 1.0)
		step = dirv * speed + Vector2(-dirv.y, dirv.x) * strafe
	step *= slow
	_virt_move = step / 4.5          # walk_speed; _virt_boost switches to run_speed
	_virt_boost = step.length() > 4.6
	_virt_rise = 0.0


func _f_steer_air(self_pos: Vector3, enemy_pos: Vector3, los: bool, slow: float) -> void:
	var a: float = _f_seed + _f_clock * F_ORBIT_RATE
	var orbit: float = F_ORBIT + (1.4 if _f_state == 0 else 0.0)
	if _f_close:
		orbit = 3.0
	var self_xz := Vector2(self_pos.x, self_pos.z)
	var enemy_xz := Vector2(enemy_pos.x, enemy_pos.z)
	var goal_xz: Vector2
	var gy: float
	if los:
		# Invasion flyer orbit: circle the target at hover altitude with the bob.
		goal_xz = Vector2(clampf(enemy_pos.x + cos(a) * orbit, -10.4, 10.4),
			clampf(enemy_pos.z + sin(a) * orbit, -10.4, 10.4))
		if _f_near_wall(goal_xz):
			# Orbit point is inside a wall — swing tighter around the target.
			goal_xz = Vector2(clampf(enemy_pos.x + cos(a) * orbit * 0.45, -10.4, 10.4),
				clampf(enemy_pos.z + sin(a) * orbit * 0.45, -10.4, 10.4))
		if not _is_path_clear(self_xz, goal_xz):
			# Orbit point is behind cover: close in on the visible target instead.
			goal_xz = enemy_xz
		gy = clampf(enemy_pos.y + F_HOVER + F_HOVER_SWING * sin(a * 0.86 + _f_seed)
			+ F_BOB * sin(a * 0.86), F_MIN_Y, F_MAX_Y)
	else:
		# Patrol "blocked → flank" in the air: climb over the 4 m maze walls
		# (inner walls top out at y = 4) and come down on top of the target.
		goal_xz = Vector2(clampf(enemy_pos.x, -10.4, 10.4), clampf(enemy_pos.z, -10.4, 10.4))
		gy = F_CRUISE
	var dvec: Vector2 = goal_xz - self_xz
	var len: float = dvec.length()
	var step := Vector2.ZERO
	if len > 0.05:
		var speed: float = minf(len * 1.1, 9.0)
		step = (dvec / len) * speed * slow
	_virt_move = step / 9.0          # FLY_SPEED; boost gives FLY_BOOST_SPEED
	_virt_boost = slow >= 0.99 and len > 8.5
	_virt_rise = clampf((gy - self_pos.y) * 0.7, -1.0, 1.0)


func _f_choose(wpn, flat: float, dy: float, los: bool) -> String:
	if str(wpn.get("_action")) != "" or str(wpn.get("_melee_action")) != "" or bool(wpn.get("slam_diving")):
		return ""
	var cd: Dictionary = wpn.get("_cd")
	var flying: bool = bool(_body_3d.get("_flying"))
	var absdy: float = absf(dy)
	# Candidates in priority order, then the AEGIS cool window + a short
	# "don't repeat the last three" rotation, so the whole Iron Man kit cycles.
	var opts: Array = []
	# 1) Patrol melee: inside lunge reach, level with the target, on the floor.
	if flat <= 3.2 and absdy < 1.35 and los and not flying and _body_3d.is_on_floor():
		opts.append("kick" if _f_chain >= 2 else "melee")
	# 2) Close-range arsenal: shock wave (6.5 m radial, shares cooldown with slam).
	if flat <= 5.4 and absdy < 2.4 and float(cd.get("shock", 0.0)) <= 0.0 and float(cd.get("slam", 0.0)) <= 0.0:
		opts.append("shock")
	# 3) Invasion dive: airborne above the target.
	if flying and dy < -1.5 and flat <= 4.4 and float(cd.get("slam", 0.0)) <= 0.0:
		opts.append("slam")
	# 4) Heavy ranged specials (their longer human cooldowns gate them):
	#    fracture 6.0s · sweep 6.8s · salvo 4.6s · chest 3.5s.
	if flat >= 4.0 and flat <= 26.0 and los and float(cd.get("fracture", 0.0)) <= 0.0:
		opts.append("fracture")
	if flat >= 2.6 and flat <= 13.0 and absdy < 2.6 and los and float(cd.get("sweep", 0.0)) <= 0.0:
		opts.append("sweep")
	if flat >= 4.2 and flat <= 22.0 and los and float(cd.get("salvo", 0.0)) <= 0.0:
		opts.append("salvo")
	if flat >= 2.8 and flat <= 15.0 and absdy < 3.4 and los and float(cd.get("chest", 0.0)) <= 0.0:
		opts.append("chest")
	# 4b) C4 sticky bomb (T): lobbed at mid range (kept outside the 6 m blast),
	#     the AI detonates it itself.
	if flat >= 8.0 and flat <= 16.0 and absdy < 3.0 and los and float(cd.get("bomb", 0.0)) <= 0.0:
		opts.append("bomb")
	# 5) Fire jets inside their 15 m cone (cheap DPS, fills the gaps).
	if flat <= 8.8 and absdy < 2.2 and los and float(cd.get("flame", 0.0)) <= 0.0:
		opts.append("jets")
	# 6) Primaries: twin beam at mid range, palm repulsor up close.
	if flat >= 3.2 and flat <= 16.0 and absdy < 3.2 and los:
		opts.append("beam")
	if flat >= 2.2 and flat <= 13.0 and absdy < 3.0 and los:
		opts.append("pulse")
	# 7) Invasion ram: airborne boost run down an open lane.
	if flying and flat >= 5.0 and flat <= 12.0 and los:
		opts.append("ram")
	if opts.is_empty():
		return ""
	for o in opts:
		if not _f_recent.has(o):
			return String(o)
	return String(opts[0])


func _f_begin(pick: String, wpn) -> void:
	_f_atk = pick
	_f_state = 1
	_f_t = 0.0
	_f_wait = 0.0
	_f_log.append(pick)
	if _f_log.size() > 64:
		_f_log.pop_front()
	_f_recent.append(pick)
	if _f_recent.size() > 3:
		_f_recent.pop_front()
	# Telegraph: AEGIS enemies flash and show a warning during draw / charge.
	wpn.call("_notify", String(F_ATTACKS[pick]["label"]))
	wpn.call("_suit_flash")


func _f_trigger(_wpn) -> void:
	match _f_atk:
		"melee", "kick":
			_virt_melee = true
			_virt_upper = (_f_atk == "kick" and _f_chain >= 2)
		"chest":    _virt_press = "chest"
		"salvo":    _virt_press = "salvo"
		"sweep":    _virt_press = "sweep"
		"shock":    _virt_press = "shock"
		"fracture": _virt_press = "fracture"
		"slam":     _virt_press = "slam"
		"bomb":     _virt_press = "bomb"


func _f_deliver(_delta: float, _wpn, self_pos: Vector3, enemy_pos: Vector3, flat_vec: Vector2, flat: float, los: bool) -> void:
	var dirv: Vector2 = flat_vec / maxf(flat, 0.001)
	var flying: bool = bool(_body_3d.get("_flying"))
	match _f_atk:
		"melee", "kick":
			# Patrol strike: a short forward lunge on the strike beat.
			if flying:
				_f_steer_air(self_pos, enemy_pos, los, F_SLOW)
			else:
				var lunge: float = clampf(0.85 - _f_t, 0.0, 0.6) * 6.0
				_virt_move = (dirv * lunge) / 4.5
				_virt_boost = false
		"pulse":
			_virt_lmb = true
			_f_steer(self_pos, enemy_pos, flat_vec, flat, los, F_SLOW)
		"beam":
			_virt_rmb = true
			_f_steer(self_pos, enemy_pos, flat_vec, flat, los, F_SLOW)
		"jets":
			_virt_flame = true
			_f_steer(self_pos, enemy_pos, flat_vec, flat, los, F_SLOW)
		"ram":
			if flying:
				_virt_move = dirv
				_virt_boost = true
				_virt_rise = clampf((enemy_pos.y + 0.9 - self_pos.y) * 0.8, -1.0, 1.0)
			else:
				_f_steer(self_pos, enemy_pos, flat_vec, flat, los, F_SLOW)
		"slam":
			_virt_move = Vector2.ZERO
			_virt_boost = false
		_:
			_f_steer(self_pos, enemy_pos, flat_vec, flat, los, F_SLOW)


func _f_finish(_wpn, diff: int) -> void:
	var atk: String = _f_atk
	_f_cool = float(F_ATTACKS[atk]["cool"]) * F_COOL[diff]
	_f_state = 3
	_f_t = 0.0
	# Rhythm: two air passes ↔ three ground attacks, so the fighter keeps mixing
	# the invasion flyer orbit with the patrol fighter's footwork.
	if bool(_body_3d.get("_flying")):
		_f_air_n += 1
		_f_ground_n = 0
		if _f_air_n >= 2:
			_f_close = true
			_f_force_air = false
			_f_air_n = 0
	else:
		_f_ground_n += 1
		_f_air_n = 0
		if _f_ground_n >= 3:
			_f_force_air = true
			_f_close = false
			_f_ground_n = 0
	if atk == "kick":
		_f_chain = 0
	elif atk == "melee":
		_f_chain = (_f_chain + 1) % 3
	_virt_lmb = false
	_virt_rmb = false
	_virt_flame = false


func _has_line_of_sight_3d() -> bool:
	if not is_instance_valid(_body_3d) or not is_instance_valid(_enemy_3d):
		return false
	var space = _body_3d.get_world_3d().direct_space_state
	var self_pos = _body_3d.global_position + Vector3.UP * 1.2
	var enemy_pos = _enemy_3d.global_position + Vector3.UP * 0.9
	var query = PhysicsRayQueryParameters3D.create(self_pos, enemy_pos)
	query.exclude = [_body_3d.get_rid(), _enemy_3d.get_rid()]
	var hit = space.intersect_ray(query)
	return hit.is_empty()


func _ai_3d_evade(to_enemy: Vector3) -> void:
	var self_pos: Vector3 = _body_3d.global_position
	var away := -to_enemy
	away.y = 0.0
	if away.length_squared() > 0.01:
		away = away.normalized()
	else:
		away = Vector3.FORWARD
		
	# Compute an evade target away from Red, biased toward the map center when near edges.
	var evade_target: Vector3 = self_pos + away * (8.5 if ai_difficulty == 2 else 6.0)
	var center_pull: Vector3 = Vector3.ZERO - self_pos
	center_pull.y = 0.0
	if absf(self_pos.x) > 9.5 or absf(self_pos.z) > 9.5:
		evade_target += center_pull.normalized() * 5.0

	# ── Survival Skills: Seek cover behind maze walls when low HP or under fire ──
	if _health_ratio(ai_player_id) < 0.45 or _hurt_timer > 0.0:
		var cover_pos := _find_best_cover_3d(self_pos)
		if cover_pos != Vector3.ZERO:
			evade_target = cover_pos
	
	# Mix in some perpendicular movement (dodging)
	var perp := Vector3(-away.z, 0.0, away.x)
	var dodge := sin(Time.get_ticks_msec() * 0.004 + _orbit_angle)
	evade_target += perp * dodge * (4.5 if ai_difficulty == 2 else 3.0)
	
	var nav_dir = _get_nav_dir(Vector2(self_pos.x, self_pos.z), Vector2(evade_target.x, evade_target.z))
	_virt_move = nav_dir
	_ai_cam_yaw = atan2(nav_dir.x, nav_dir.y)

	if _is_blue_ai() and not GameManager.is_armed(ai_player_id):
		_maybe_plant_clone_3d(evade_target)

	if abs(dodge) > 0.75 and randf() < (0.08 if ai_difficulty == 2 else 0.04):
		_virt_jump = true


func _find_best_cover_3d(self_pos: Vector3) -> Vector3:
	var nodes := [
		Vector3(-10, 0.9, -10), Vector3(-10, 0.9, 10),
		Vector3(10, 0.9, -10), Vector3(10, 0.9, 10),
		Vector3(-4, 0.9, -8), Vector3(4, 0.9, 8)
	]
	var best_pos := Vector3.ZERO
	var best_dist := INF
	if not is_instance_valid(_enemy_3d):
		return best_pos

	var space := _body_3d.get_world_3d().direct_space_state
	var enemy_head := _enemy_3d.global_position + Vector3.UP * 1.2

	for n in nodes:
		var query := PhysicsRayQueryParameters3D.create(enemy_head, n)
		query.exclude = [_enemy_3d.get_rid(), _body_3d.get_rid()]
		var hit := space.intersect_ray(query)
		# If ray intersects a wall, node 'n' is behind cover!
		if not hit.is_empty():
			var d := self_pos.distance_to(n)
			if d < best_dist:
				best_dist = d
				best_pos = n
	return best_pos


func _maybe_plant_clone_3d(preferred_pos: Vector3) -> void:
	if _clone_timer > 0.0 or _valid_blue_clones().size() >= 5:
		return
	# Anchors are placed in secret while Red is not watching. Never while hurt,
	# low, or inside Red's line of sight: being attacked must not spawn a
	# double next to Blue (that read as "every hit duplicates Blue").
	if _hurt_timer > 0.0 or _plant_lock > 0.0 or _health_ratio(ai_player_id) < 0.45 \
			or _has_line_of_sight_3d() or _red_can_see_blue_3d():
		return
	var pos := preferred_pos
	pos.x = clampf(pos.x, -11.0, 11.0)
	pos.z = clampf(pos.z, -11.0, 11.0)
	pos.y = 0.9
	# Do not stack clones too tightly. They are escape anchors, not decorations.
	for c in _valid_blue_clones():
		if c.global_position.distance_to(pos) < 3.0:
			return
	_virt_clone_pos = pos
	print("[CLONE] AI plant pid=%d num=%d pos=%s hp=%.0f hurt=%.2f lock=%.2f" % [ai_player_id, _valid_blue_clones().size() + 1, str(pos), GameManager.get_health(ai_player_id), _hurt_timer, _plant_lock])
	_clone_timer = 9.0 if ai_difficulty == 2 else 14.0


## Strict "can Red see Blue?" test: world geometry only (collision_mask = 1),
## three rays from Red's eye to Blue's head / chest / feet. Clones and other
## bodies never count as cover.
func _red_can_see_blue_3d() -> bool:
	if not is_instance_valid(_body_3d) or not is_instance_valid(_enemy_3d):
		return true
	var space = _enemy_3d.get_world_3d().direct_space_state
	var eye: Vector3 = _enemy_3d.global_position + Vector3.UP * 1.55
	var base: Vector3 = _body_3d.global_position
	for dy in [1.5, 1.0, 0.35]:
		var q := PhysicsRayQueryParameters3D.create(eye, base + Vector3.UP * float(dy))
		q.collision_mask = 1
		q.exclude = [_body_3d.get_rid(), _enemy_3d.get_rid()]
		if space.intersect_ray(q).is_empty():
			return true
	return false


func _should_body_hop_3d(dist: float) -> bool:
	if not _is_blue_ai() or GameManager.is_armed(ai_player_id) or _body_hop_timer > 0.0:
		return false
	var clones: Array = _valid_blue_clones()
	if clones.is_empty():
		return false
	var hidden := not _has_line_of_sight_3d()
	var low_health := _health_ratio(ai_player_id) < 0.45
	return hidden and (dist < 18.0 or low_health)


func _ai_3d_body_hop() -> void:
	var best_clone = null
	var best_score := -INF
	for c in _valid_blue_clones():
		var cpos: Vector3 = c.global_position
		var red_dist := cpos.distance_to(_enemy_3d.global_position)
		var self_gain := cpos.distance_to(_body_3d.global_position)
		var score := red_dist + self_gain * 0.35
		if _is_clone_hidden_from_enemy(c):
			score += 10.0
		if score > best_score:
			best_score = score
			best_clone = c
	if best_clone != null:
		_virt_body_hop = int(best_clone.get("clone_number"))
		_body_hop_timer = 4.0


func _valid_blue_clones() -> Array:
	var clones: Array = []
	for c in get_tree().get_nodes_in_group("p%d_body_3d" % ai_player_id):
		if c == _body_3d:
			continue
		if not is_instance_valid(c):
			continue
		if bool(c.get("is_idle_clone")) and int(c.get("clone_number")) > 0:
			clones.append(c)
	return clones


func _is_clone_hidden_from_enemy(clone: Node3D) -> bool:
	if not is_instance_valid(clone) or not is_instance_valid(_enemy_3d):
		return false
	var space := clone.get_world_3d().direct_space_state
	var from := _enemy_3d.global_position + Vector3.UP * 1.2
	var to := clone.global_position + Vector3.UP * 0.9
	var query := PhysicsRayQueryParameters3D.create(from, to)
	query.exclude = [_enemy_3d.get_rid(), clone.get_rid()]
	var hit := space.intersect_ray(query)
	return not hit.is_empty()


func _health_ratio(player_id: int) -> float:
	if not is_instance_valid(GameManager):
		return 1.0
	var max_health: float = maxf(float(GameManager.max_health), 1.0)
	return clampf(float(GameManager.get_health(player_id)) / max_health, 0.0, 1.0)


# ══════════════════════════════════════════════════════════════════════════════
# 2-D BRAIN  (State B — Blue wields the AEGIS 2D kit; Red grapples)
# ══════════════════════════════════════════════════════════════════════════════
func _tick_2d(delta: float) -> void:
	if not is_instance_valid(_body_2d) or not is_instance_valid(_enemy_2d):
		_zero_virtual_inputs()
		return
	if _body_2d.get("_is_dead"):
		# AI itself is dead — stop all inputs and clear navigation state.
		_zero_virtual_inputs()
		_tactical_path_2d.clear()
		return
	if _enemy_2d.get("_is_dead"):
		# Target is dead / respawning — freeze in place, clear path, wait.
		_zero_virtual_inputs()
		_tactical_path_2d.clear()
		_replan_timer_2d = 1.5  # wait 1.5s before re-evaluating after kill
		_last_los_state = false
		return

	if _tactical_graph_2d == null:
		var graph_script := load("res://Scripts/TacticalGraph2D.gd") as GDScript
		if graph_script:
			_tactical_graph_2d = graph_script.new()
			_tactical_graph_2d.build_graph(_body_2d.get_world_2d().direct_space_state)

	_replan_timer_2d -= delta
	_path_age_2d += delta
	var self_pos: Vector2  = _body_2d.global_position
	var enemy_pos: Vector2 = _enemy_2d.global_position
	var to_enemy: Vector2  = enemy_pos - self_pos
	var dist: float        = to_enemy.length()

	var space := _body_2d.get_world_2d().direct_space_state
	var has_los := _has_line_of_sight_2d()

	# Build GOAP Belief State
	var beliefs := {
		"has_los": has_los,
		"is_on_wall": _body_2d.is_on_wall(),
		"is_on_ceiling": _body_2d.is_on_ceiling(),
		"is_on_floor": _body_2d.is_on_floor(),
		"stuck": _stuck_2d_timer > 0.25,
		"target_dist": dist,
		"health_ratio": _health_ratio(ai_player_id),
		"target_dead": _enemy_2d.get("_is_dead") == true
	}

	# Replan if: path empty, enemy moved >90px, or LOS flipped — but give path at
	# least 0.60s of life so Age grows and we don't spam the evaluator.
	var should_replan := _tactical_path_2d.is_empty() \
		or (_replan_timer_2d <= 0.0 \
			and (enemy_pos.distance_to(_last_target_enemy_pos) > 90.0 \
				or has_los != _last_los_state))
	if should_replan:
		_replan_timer_2d = 0.60   # 600ms commitment window (was 250ms)
		_last_target_enemy_pos = enemy_pos
		_last_los_state = has_los
		_active_goal_2d = GOAPPlanner2D.evaluate_best_goal(beliefs)

		# Goal-aware node selection with hysteresis
		var eval_result: Dictionary = TacticalEvaluator2D.select_best_attack_node(
			_tactical_graph_2d, self_pos, enemy_pos, space,
			_body_2d.get_rid(), _enemy_2d.get_rid(),
			_active_goal_2d,
			_target_attack_node_id,
			_current_node_score
		)
		var new_node_id: int = eval_result.get("id", -1)
		var new_score: float = eval_result.get("score", -999999.0)

		if _traversal_executor_2d == null:
			var exec_script := load("res://Scripts/TraversalExecutor2D.gd") as GDScript
			if exec_script:
				_traversal_executor_2d = exec_script.new()

		# Only change the tactical node (and recompute path) when the evaluator
		# actually selected a DIFFERENT node after beating the hysteresis threshold.
		if new_node_id != _target_attack_node_id and new_node_id != -1 and _tactical_graph_2d != null:
			_target_attack_node_id = new_node_id
			_current_node_score    = new_score
			_path_age_2d = 0.0    # path genuinely changed — reset age
			var path_res = _tactical_graph_2d.call("get_smoothed_path_positions", self_pos, _target_attack_node_id, space)
			if path_res is Array and not path_res.is_empty():
				_tactical_path_2d = path_res

			var edges_res = _tactical_graph_2d.call("get_traversal_edges", self_pos, _target_attack_node_id, space)
			if edges_res is Array and not edges_res.is_empty():
				_traversal_edges_2d = edges_res
				if _traversal_executor_2d != null:
					_traversal_executor_2d.call("start_edge", _traversal_edges_2d[0], self_pos)

			if (_tactical_path_2d.size() <= 1) and not has_los:
				var enemy_node: int = _tactical_graph_2d.call("get_nearest_node_id", enemy_pos)
				if enemy_node != -1 and enemy_node != _target_attack_node_id:
					var enemy_path = _tactical_graph_2d.call("get_smoothed_path_positions", self_pos, enemy_node, space)
					if enemy_path is Array and not enemy_path.is_empty():
						_tactical_path_2d = enemy_path
			# Log only when node actually changed
			var ai_tag_ev := "RED 2D AI" if ai_player_id == 1 else "BLUE 2D AI"
			var goal_names_ev: Array[String] = ["ELIMINATE", "GAIN_LOS", "FLANK", "UNSTICK", "TARGET_DEAD"]
			var goal_str_ev: String = goal_names_ev[_active_goal_2d] if _active_goal_2d >= 0 and _active_goal_2d < goal_names_ev.size() else "?"
			var state_names_ev: Array[String] = ["SEEK", "STRAFE", "EVADE", "BODY_HOP", "GRAPPLE"]
			var state_str_ev: String = state_names_ev[_state] if _state >= 0 and _state < state_names_ev.size() else "?"
			var dist_to_wp_ev: float = 0.0
			if not _tactical_path_2d.is_empty():
				dist_to_wp_ev = self_pos.distance_to(_tactical_path_2d[0])
			print("[%s] ► Goal:%s | State:%s | Node:%d(score:%.0f) | Path:%d | LOS:%s | DWP:%.0f | DE:%.0f | Age:%.2fs" % [
				ai_tag_ev, goal_str_ev, state_str_ev, _target_attack_node_id, _current_node_score,
				_tactical_path_2d.size(), has_los, dist_to_wp_ev, dist, _path_age_2d
			])
		else:
			# Same node kept — still log periodically so user sees Age growing
			if int(_path_age_2d * 10.0) % 10 == 0 and _path_age_2d > 0.05:
				var ai_tag_ev := "RED 2D AI" if ai_player_id == 1 else "BLUE 2D AI"
				var goal_names_ev: Array[String] = ["ELIMINATE", "GAIN_LOS", "FLANK", "UNSTICK", "TARGET_DEAD"]
				var goal_str_ev: String = goal_names_ev[_active_goal_2d] if _active_goal_2d >= 0 and _active_goal_2d < goal_names_ev.size() else "?"
				var dist_to_wp_ev: float = 0.0
				if not _tactical_path_2d.is_empty():
					dist_to_wp_ev = self_pos.distance_to(_tactical_path_2d[0])
				print("[%s] — Goal:%s | Node:%d(held) | Path:%d | LOS:%s | DWP:%.0f | DE:%.0f | Age:%.2fs" % [
					ai_tag_ev, goal_str_ev, _target_attack_node_id,
					_tactical_path_2d.size(), has_los, dist_to_wp_ev, dist, _path_age_2d
				])



	# ── Traversal Execution Ownership ─────────────────────────────────────────
	# If TraversalExecutor is actively running a macro, it has EXCLUSIVE ownership
	# over virtual inputs (move, jump). No other state machine or strafe loop
	# may overwrite the macro's input execution.
	if _traversal_executor_2d != null and _traversal_executor_2d.call("is_active"):
		if _traversal_edges_2d.is_empty():
			# Orphaned macro (edge queue already dropped): release the lock
			# instead of freezing the whole brain.
			_traversal_executor_2d.call("cancel")
		else:
			var macro_dir := _get_nav_dir_2d(self_pos, enemy_pos)
			_virt_move = macro_dir
			_virt_mouse_world = _predict_enemy_2d(enemy_pos)
			return # EXCLUSIVE LOCKOUT — Early return while macro runs!

	var is_ai_armed: bool = GameManager.is_armed(ai_player_id) if is_instance_valid(GameManager) else (ai_player_id == 2)

	# ── Path: 0 Arrival Stance ─────────────────────────────────────────────────
	# If navigation path is complete (Path: 0) and no macro is active:
	# • If we have LOS + weapons → combat strafe
	# • If no LOS (holding cover node) → stand ground, zero input oscillation!
	if _tactical_path_2d.is_empty() and _traversal_edges_2d.is_empty():
		_virt_mouse_world = _predict_enemy_2d(enemy_pos)
		if is_ai_armed and has_los:
			_ai_2d_strafe(to_enemy, dist, enemy_pos)
		else:
			_virt_move = Vector2.ZERO # Hold cover position cleanly
		return

	# ── State selection ───────────────────────────────────────────────────────
	if is_ai_armed and _active_goal_2d == GOAPPlanner2D.GoalType.ELIMINATE_TARGET and has_los:
		_state = AIState.STRAFE
		_tactical_path_2d.clear() # Drop nav path — switch to combat movement
	elif _decision_timer <= 0.0:
		_decision_timer = DECISION_RATE[ai_difficulty]
		if is_ai_armed:
			_state = AIState.STRAFE if dist < 560.0 and _has_line_of_sight_2d() else AIState.SEEK
		else:
			if (dist < 420.0 or _health_ratio(ai_player_id) < 0.5) and _grapple_timer <= 0.0 and _is_red_ai():
				_state = AIState.GRAPPLE
			else:
				_state = AIState.EVADE

	if _strafe_timer <= 0.0:
		_strafe_timer = STRAFE_PERIOD[ai_difficulty]
		_strafe_dir   = -_strafe_dir

	match _state:
		AIState.SEEK:
			_ai_2d_seek(to_enemy, enemy_pos)
		AIState.STRAFE:
			_ai_2d_strafe(to_enemy, dist, enemy_pos)
		AIState.EVADE:
			_ai_2d_evade(to_enemy)
		AIState.GRAPPLE:
			_ai_2d_grapple_escape(to_enemy)



func _ai_2d_seek(to_enemy: Vector2, enemy_pos: Vector2) -> void:
	if not is_instance_valid(_body_2d):
		return

	var self_pos := _body_2d.global_position
	var nav_dir := _get_nav_dir_2d(self_pos, enemy_pos)

	_virt_move = _apply_surface_frame_2d(nav_dir, to_enemy)
	_virt_mouse_world = _predict_enemy_2d(enemy_pos)

	var is_ai_armed: bool = GameManager.is_armed(ai_player_id) if is_instance_valid(GameManager) else true
	if is_ai_armed and _react_timer <= 0.0 and _has_line_of_sight_2d():
		_virt_fire   = true
		_react_timer = REACT_DELAY[ai_difficulty]


func _ai_2d_strafe(to_enemy: Vector2, dist: float, enemy_pos: Vector2) -> void:
	var ideal_dist := 330.0 if ai_difficulty == 2 else 260.0
	if _health_ratio(ai_player_id) < 0.35:
		ideal_dist += 130.0
	var dist_err   := dist - ideal_dist
	_virt_move.x   = _strafe_dir

	# Close contact anti-stacking vault
	if dist < 65.0:
		_virt_jump = true
		var self_pos: Vector2 = _body_2d.global_position if is_instance_valid(_body_2d) else Vector2.ZERO
		if absf(self_pos.x) > 340.0:
			_virt_move.x = -signf(self_pos.x) # push toward arena center off wall
		else:
			_virt_move.x = -signf(to_enemy.x)
	elif dist_err > 120.0:
		_virt_move.x = sign(to_enemy.x)
	elif dist_err < -100.0:
		_virt_move.x = -sign(to_enemy.x)
	_virt_move.y = sign(to_enemy.y) if abs(to_enemy.y) > 140.0 else 0.0
	if _virt_move.length_squared() > 1.0:
		_virt_move = _virt_move.normalized()
	_virt_move = _apply_surface_frame_2d(_virt_move, to_enemy)

	_virt_mouse_world = _predict_enemy_2d(enemy_pos)

	if randf() < (0.004 if ai_difficulty == 2 else 0.002):
		_virt_jump = true

	var is_ai_armed: bool = GameManager.is_armed(ai_player_id) if is_instance_valid(GameManager) else true
	if is_ai_armed and _react_timer <= 0.0 and _has_line_of_sight_2d():
		_virt_fire   = true
		_react_timer = REACT_DELAY[ai_difficulty]


func _ai_2d_evade(to_enemy: Vector2) -> void:
	var away := -to_enemy
	if away.length_squared() < 0.01:
		away = Vector2.RIGHT
	_virt_move = away.normalized()
	# Prefer climbing up/onto walls in 2D to break the assassin's direct shot.
	if to_enemy.length() < 360.0:
		_virt_move.y = -1.0
		_virt_move = _virt_move.normalized()
	var dodge := sin(Time.get_ticks_msec() * 0.004)
	if abs(dodge) > 0.6:
		_virt_jump = true
	# Climb away from the enemy when wall-mounted; move.x would be discarded.
	if _is_wall_mounted_2d():
		_virt_move.y = -signf(to_enemy.y) if absf(to_enemy.y) > 40.0 else -1.0
		# Wedged in a wall top/bottom corner (or pressed against the ceiling
		# seam): kick off the wall instead of grinding the corner forever —
		# Red used to sit frozen in the top-left corner for the whole round.
		if _stuck_2d_timer > 0.18 or (is_instance_valid(_body_2d) and _body_2d.is_on_ceiling()):
			_virt_walljump = true
	elif is_instance_valid(_body_2d) and _body_2d.is_on_ceiling() and _stuck_2d_timer > 0.18:
		# Hanging on the ceiling with nowhere to slide: drop off.
		_virt_walljump = true
	_virt_mouse_world = _body_2d.global_position + to_enemy.normalized() * 200.0


func _ai_2d_grapple_escape(to_enemy: Vector2) -> void:
	_ai_2d_evade(to_enemy)
	if not _is_red_ai() or GameManager.is_armed(ai_player_id):
		return
	# Red is the 2D grappler. Grapple is a two-press action: first opens the reticle,
	# second fires it. Read the player's grapple state so the AI can respond correctly.
	var grapple_state: int = int(_body_2d.get("_grapple_state")) if is_instance_valid(_body_2d) else 0
	if (grapple_state == 0 or grapple_state == 1) and _grapple_timer <= 0.0:
		_virt_grapple = true
		_grapple_timer = 1.4
	# Bias reticle steering upward and away from the assassin so escapes choose walls/ceiling.
	var x_dir: float = -signf(to_enemy.x)
	if x_dir == 0.0:
		x_dir = _strafe_dir
	_virt_move = Vector2(x_dir, -1.0).normalized()


func _smart_2d_move_toward(to_enemy: Vector2) -> Vector2:
	if is_instance_valid(_body_2d) and is_instance_valid(_enemy_2d) and not _has_line_of_sight_2d():
		var astar_dir := _get_nav_dir_2d(_body_2d.global_position, _enemy_2d.global_position)
		if astar_dir.length_squared() > 0.01:
			return _apply_surface_frame_2d(astar_dir, to_enemy)

	var move := Vector2.ZERO
	move.x = signf(to_enemy.x)
	if move.x == 0.0:
		move.x = 1.0
	move.y = signf(to_enemy.y) if absf(to_enemy.y) > 40.0 else 0.0

	if is_instance_valid(_body_2d):
		if _body_2d.is_on_wall():
			move.x = -signf(to_enemy.x)
			if move.x == 0.0: move.x = -1.0
			move.y = -1.0
			_virt_jump = true
		elif _body_2d.is_on_ceiling() and absf(to_enemy.y) > 40.0:
			_virt_jump = true # Drop off ceiling!

	return _apply_surface_frame_2d(move.normalized(), to_enemy)


func _is_wall_mounted_2d() -> bool:
	# MoveState: 0=FLOOR 1=WALL_LEFT 2=WALL_RIGHT 3=CEILING 4=AIR 5=GRAPPLE
	if not is_instance_valid(_body_2d):
		return false
	var st: int = int(_body_2d.get("_current_state"))
	return st == 1 or st == 2


## Drop queued traversal edges and cancel the running macro (if any).
func _abort_macro_2d() -> void:
	if not _traversal_edges_2d.is_empty():
		_traversal_edges_2d.clear()
	if _traversal_executor_2d != null and _traversal_executor_2d.call("is_active"):
		_traversal_executor_2d.call("cancel")


func _apply_surface_frame_2d(move: Vector2, to_enemy: Vector2) -> Vector2:
	# On a wall the body ignores move.x entirely (it is overwritten by the
	# wall-stick velocity), so horizontal intent has to become vertical climb.
	if _is_wall_mounted_2d():
		if absf(move.y) > 0.05:
			return move
		var climb: float = signf(to_enemy.y)
		if climb == 0.0:
			climb = -1.0
		return Vector2(move.x, climb)
	return move


func _has_line_of_sight_2d() -> bool:
	if not is_instance_valid(_body_2d) or not is_instance_valid(_enemy_2d):
		return false
	return _is_path_clear_2d(_body_2d.global_position, _enemy_2d.global_position)


func _predict_enemy_2d(enemy_pos: Vector2) -> Vector2:
	if not is_instance_valid(_enemy_2d):
		return enemy_pos
	# 2D fire is a hitscan raycast, so there is no travel time to lead.
	var spread: float = AIM_SPREAD[ai_difficulty]
	return enemy_pos + Vector2(
		randf_range(-spread * 3.0, spread * 3.0),
		randf_range(-spread * 2.0, spread * 2.0))


func _find_best_2d_shelf_route(self_pos: Vector2, enemy_pos: Vector2) -> float:
	if not is_instance_valid(_body_2d):
		return -1.0 if enemy_pos.x < self_pos.x else 1.0

	var space := _body_2d.get_world_2d().direct_space_state
	var left_drop_x: float = -9999.0
	var right_drop_x: float = 9999.0

	# Scan left for drop edge (downward raycast missing floor)
	for step in range(20, 500, 25):
		var test_pos := self_pos + Vector2(-step, 5.0)
		var ray_end  := self_pos + Vector2(-step, 50.0)
		var q := PhysicsRayQueryParameters2D.create(test_pos, ray_end)
		q.exclude = [_body_2d.get_rid()]
		if space.intersect_ray(q).is_empty():
			left_drop_x = self_pos.x - step
			break

	# Scan right for drop edge
	for step in range(20, 500, 25):
		var test_pos := self_pos + Vector2(step, 5.0)
		var ray_end  := self_pos + Vector2(step, 50.0)
		var q := PhysicsRayQueryParameters2D.create(test_pos, ray_end)
		q.exclude = [_body_2d.get_rid()]
		if space.intersect_ray(q).is_empty():
			right_drop_x = self_pos.x + step
			break

	var dist_left  := absf(self_pos.x - left_drop_x)  + absf(left_drop_x - enemy_pos.x)  if left_drop_x > -9000.0 else 99999.0
	var dist_right := absf(self_pos.x - right_drop_x) + absf(right_drop_x - enemy_pos.x) if right_drop_x < 9000.0  else 99999.0

	if dist_left < dist_right:
		return -1.0 # Route Left!
	elif dist_right < dist_left:
		return 1.0  # Route Right!
	else:
		return -1.0 if enemy_pos.x < self_pos.x else 1.0
