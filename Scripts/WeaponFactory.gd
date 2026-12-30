extends Node3D
class_name WeaponFactory

## WeaponFactory.gd — P1 (Iron Man) ATTACKING arsenal, ported from AEGIS
## (github.com/Mnilax/aegis: main.js shoot(), pilot-actions.js, specials.js).
##
## Every AEGIS attacking weapon lives here, mapped onto the 3D attacking side:
##   LMB ............... Palm Repulsor pulses (12 dmg, 0.151 s, alternating palms;
##                       every 3rd shot fires twin palms for 24 — AEGIS "Pulsar").
##   RMB (hold) ........ Twin Repulsor Beam (6 dmg / 0.092 s, continuous laser).
##   1 ................. Core Burst — chest beam (0.46 s charge, 4 x 12 dmg ticks).
##   2 ................. Shoulder Salvo — 6 homing rockets, 8 dmg each.
##   3 (hold) .......... Fire Jets — flamethrower, 5 dmg / 0.094 s, 15 m, 3.1 s.
##   4 ................. Solar Sweep — twin arm beams sweep a 32 m arc, 20 dmg.
##   Q ................. Shock Wave — 6.5 m radial burst, 22 dmg, 3.6 s cd.
##   X ................. Fracture — long-range rupture blast, 45 dmg in 4.5 m, 6 s cd.
##   E (flying) ........ Dive Slam — dive at 62 m/s, 40 dmg in 5 m on impact.
##   F ................. Melee combo: Jab / Cross / Kick, +W before the 3rd = Uppercut.
##   Shift boost ram ... 18 dmg when boosting into P2 at speed (1.4 s per target).
##   T ................. C4 sticky bomb (legacy Di-Wall weapon; G detonates).
##
## The AI drives it through set_weapon(Weapon preset) + try_fire(); the human
## through set_controls(). Exposes shoot_t / hurt_t for AnimationLayers.

enum Weapon { PULSE = 0, BEAM = 1, JETS = 2 }

const DMG_PULSE := 12.0
const DMG_PULSE_TWIN := 24.0
const CD_PULSE := 0.151
const DMG_BEAM := 6.0
const CD_BEAM := 0.092
const DMG_JET := 5.0
const CD_JET := 0.094
const JET_RANGE := 15.0
const DMG_CHEST := 12.0
const CHEST_TICK := 0.085
const CD_CHEST := 3.5
const DMG_SALVO := 8.0
const CD_SALVO := 4.6
const SALVO_COUNT := 6
const DMG_SWEEP := 20.0
const CD_SWEEP := 6.8
const DMG_SHOCK := 22.0
const SHOCK_RADIUS := 6.5
const CD_SHOCK := 3.6
const DMG_FRACTURE := 45.0
const FRACTURE_RADIUS := 4.5
const CD_FRACTURE := 6.0
const DMG_SLAM := 40.0
const SLAM_RADIUS := 5.0
const DMG_RAM := 18.0
const RAM_CD := 1.4
const MELEE_DMG := [8.0, 10.0, 16.0, 18.0]     # jab, cross, kick, uppercut
const MELEE_DUR := [0.365, 0.435, 0.58, 0.593]

const WALL_DMG_SCALE := 0.75                     # weapon damage -> Glue Wall durability
const CYAN := Color(0.50, 0.93, 1.0)
const CORE_COL := Color(0.62, 0.96, 1.0)
const SWEEP_COL := Color(1.0, 0.12, 0.22)
const JET_COL := Color(1.0, 0.45, 0.11)
const FRACT_COL := Color(1.0, 0.62, 0.28)

@export var damage: float = DMG_PULSE
@export var weapon_range: float = 60.0
@export var fire_cooldown: float = CD_PULSE
@export var muzzle_height: float = 1.2

var shoot_t: float = 0.0
var hurt_t: float = 0.0
var cooldown: float = 0.0
var grenade_cd: float = 0.0
var current_weapon: int = Weapon.PULSE
var slam_diving: bool = false
var manual_controls: bool = false
var stats_shots: int = 0

var _player: CharacterBody3D
var _player_id: int = 1
var _joints: Dictionary = {}
var _hand_r: Node3D
var _t: float = 0.0

# controls (human)
var _ctrl_lmb: bool = false
var _ctrl_rmb: bool = false
var _ctrl_flame: bool = false
var _ctrl_press: String = ""

# timers / state
var _cd: Dictionary = {"chest": 0.0, "salvo": 0.0, "flame": 0.0, "sweep": 0.0,
	"shock": 0.0, "fracture": 0.0, "slam": 0.0, "bomb": 0.0}
var _pulse_cd: float = 0.0
var _beam_cd: float = 0.0
var _ram_cd: float = 0.0
var _hand: int = 0
var _action: String = ""
var _action_t: float = 0.0
var _action_dur: float = 1.0
var _tick_acc: float = 0.0
var _chest_fired: bool = false
var _salvo_i: int = 0
var _sweep_hit: bool = false
var _fracture_done: bool = false

var _jet_on: bool = false
var _jet_t: float = 0.0
var _jet_cd: float = 0.0
var _ai_jet_hold: float = 0.0

var _melee_action: String = ""
var _melee_idx: int = 0
var _melee_t: float = 0.0
var _melee_delivered: bool = false
var _melee_chain: int = 0
var _melee_chain_life: float = 0.0

var _rockets: Array = []

# visuals
var _core_mi: MeshInstance3D
var _beam_mi: MeshInstance3D
var _charge_mi: MeshInstance3D
var _flash_light: OmniLight3D
var _sweep_mis: Array[MeshInstance3D] = []
var _jet_mis: Array[MeshInstance3D] = []
var _rocket_mat: StandardMaterial3D
var _rocket_tail_mat: StandardMaterial3D
var _built: bool = false


func init(player: CharacterBody3D, pid: int) -> void:
	_player = player
	_player_id = pid


## Called by SkeletonBuilder / IronManSuit — attaches the AEGIS emitters.
func build(hand_r: Node3D, _gear: StandardMaterial3D) -> void:
	_hand_r = hand_r
	_build_visuals()


func _build_visuals() -> void:
	if _built:
		return
	_built = true
	_core_mi = _mk_rod(CORE_COL, 3.0)
	_beam_mi = _mk_rod(CYAN, 3.6)
	for _i in range(2):
		_sweep_mis.append(_mk_rod(SWEEP_COL, 3.2))
	for _i in range(2):
		_jet_mis.append(_mk_rod(JET_COL, 2.2))
	_charge_mi = MeshInstance3D.new()
	var cs := SphereMesh.new()
	cs.radius = 1.0
	cs.height = 2.0
	cs.radial_segments = 16
	cs.rings = 8
	_charge_mi.mesh = cs
	_charge_mi.material_override = _mk_add_mat(Color(0.85, 0.98, 1.0), 5.0)
	_charge_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_charge_mi.visible = false
	add_child(_charge_mi)
	_flash_light = OmniLight3D.new()
	_flash_light.light_color = CYAN
	_flash_light.light_energy = 0.0
	_flash_light.omni_range = 7.0
	add_child(_flash_light)
	_rocket_mat = _mk_add_mat(Color(1.0, 0.72, 0.35), 6.0)
	_rocket_mat.albedo_color = Color(1.0, 0.72, 0.35, 1.0)
	_rocket_tail_mat = _mk_add_mat(Color(1.0, 0.42, 0.1), 2.4)
	_rocket_tail_mat.albedo_color = Color(1.0, 0.42, 0.1, 0.7)


func _mk_add_mat(col: Color, energy: float) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(col.r, col.g, col.b, 0.85)
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.emission_enabled = true
	m.emission = col
	m.emission_energy_multiplier = energy
	return m


func _mk_rod(col: Color, energy: float) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var cm := CylinderMesh.new()
	cm.top_radius = 1.0
	cm.bottom_radius = 1.0
	cm.height = 1.0
	cm.radial_segments = 12
	cm.rings = 1
	mi.mesh = cm
	mi.material_override = _mk_add_mat(col, energy)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.visible = false
	add_child(mi)
	return mi


func _place_rod(mi: MeshInstance3D, a: Vector3, b: Vector3, r: float) -> void:
	var d: Vector3 = b - a
	var l: float = d.length()
	if l < 0.02:
		mi.visible = false
		return
	var dir: Vector3 = d / l
	var upv: Vector3 = Vector3.UP if absf(dir.dot(Vector3.UP)) < 0.97 else Vector3.RIGHT
	var b2: Basis = Basis.looking_at(dir, upv) * Basis(Vector3.RIGHT, -PI * 0.5)
	mi.global_transform = Transform3D(b2 * Basis.from_scale(Vector3(r, l, r)), a + d * 0.5)
	mi.visible = true


# ── Lifecycle ────────────────────────────────────────────────────────────────
func tick(delta: float) -> void:
	var __pt := Time.get_ticks_usec()
	tick_prof(delta)
	GameManager.prof_add("wpn3d", __pt)


func tick_prof(delta: float) -> void:
	if _player == null or not is_instance_valid(_player):
		return
	_t += delta
	_sync_joints()
	if not _built:
		_build_visuals()
	shoot_t = maxf(0.0, shoot_t - delta)
	hurt_t = maxf(0.0, hurt_t - delta)
	cooldown = maxf(0.0, cooldown - delta)
	grenade_cd = maxf(0.0, grenade_cd - delta)
	_pulse_cd = maxf(0.0, _pulse_cd - delta)
	_ram_cd = maxf(0.0, _ram_cd - delta)
	for k in _cd.keys():
		_cd[k] = maxf(0.0, float(_cd[k]) - delta)
	if _melee_chain_life > 0.0:
		_melee_chain_life = maxf(0.0, _melee_chain_life - delta)
		if _melee_chain_life <= 0.0:
			_melee_chain = 0

	# Per-frame visual reset — active systems turn their pieces back on below.
	_flash_light.light_energy = 0.0
	_charge_mi.visible = false
	for mi in _sweep_mis:
		mi.visible = false
	for mi in _jet_mis:
		mi.visible = false

	_tick_melee(delta)
	_tick_action(delta)
	_tick_rockets(delta)
	_tick_ram()
	if slam_diving and not bool(_player.get("_flying")):
		slam_impact()

	var can_fire: bool = _alive_and_armed_3d() and _action == "" and _melee_action == "" and not slam_diving
	# Humans (Player3D key polling) and the AI fighter (AIController virtual
	# controls) both arrive through set_controls(), so the whole arsenal — held
	# LMB / RMB / flame plus the 1·2·4·Q·X·E·T presses — works for either.
	if can_fire:
		if _ctrl_lmb and _pulse_cd <= 0.0:
			_fire_pulse()
		if _ctrl_rmb:
			_arm_beam(delta)
		else:
			_beam_mi.visible = false
		_arm_flame(delta, true)
		if _ctrl_press != "":
			_handle_press(_ctrl_press)
	else:
		_beam_mi.visible = false
		if _jet_on:
			_jet_on = false
			_cd["flame"] = 2.45 if _jet_t > 2.0 else 0.61
	_ctrl_press = ""
	# Legacy AI hook (try_fire): kept for the smoke test / older brains.
	if _ai_jet_hold > 0.0:
		_ai_jet_hold = maxf(0.0, _ai_jet_hold - delta)
		if can_fire and not _ctrl_flame:
			var saved_flame: bool = _ctrl_flame
			_ctrl_flame = true
			_arm_flame(delta, true)
			_ctrl_flame = saved_flame


func _sync_joints() -> void:
	if not _joints.is_empty():
		return
	var sk = _player.get("_skeleton")
	if sk and is_instance_valid(sk):
		var j = sk.get("joints")
		if j is Dictionary:
			_joints = j


func _is_ai() -> bool:
	if _player == null:
		return false
	var c = _player.get("ai_controller")
	return c != null and is_instance_valid(c)


func _alive_and_armed_3d() -> bool:
	if _player == null or not is_instance_valid(_player) or GameManager == null:
		return false
	if not GameManager.is_armed(_player_id) or not GameManager.is_3d_mode:
		return false
	if bool(_player.get("_is_dead")) or bool(_player.get("_has_won")) or bool(_player.get("_is_prone")):
		return false
	return true


func clear_all() -> void:
	if not _built:
		_build_visuals()
	for r in _rockets:
		var n = r.get("node")
		if n and is_instance_valid(n):
			n.queue_free()
	_rockets.clear()
	_action = ""
	_action_t = 0.0
	_melee_action = ""
	_melee_t = 0.0
	_melee_delivered = false
	_melee_chain = 0
	_melee_chain_life = 0.0
	_jet_on = false
	_jet_t = 0.0
	slam_diving = false
	if _beam_mi: _beam_mi.visible = false
	for mi in _sweep_mis:
		if mi: mi.visible = false
	for mi in _jet_mis:
		if mi: mi.visible = false
	if _core_mi: _core_mi.visible = false
	if _charge_mi: _charge_mi.visible = false
	for k in _cd.keys():
		_cd[k] = 0.0
	_pulse_cd = 0.0
	_beam_cd = 0.0
	_ram_cd = 0.0


# ── Public API kept from the old gun-based WeaponFactory ─────────────────────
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
	_beam_mi.visible = false
	if _jet_on:
		_jet_on = false
		_cd["flame"] = 2.45 if _jet_t > 2.0 else 0.61


## AI preset selection (and reset_state). 0 = Palm Repulsor, 1 = Twin Beam, 2 = Fire Jets.
func set_weapon(w: int) -> void:
	if current_weapon == w:
		return
	current_weapon = w
	cooldown = 0.3
	_beam_mi.visible = false
	_jet_on = false
	if GameManager:
		GameManager.pop_weapon_name(_player_id, get_weapon_name(w))


func get_weapon_name(w: int) -> String:
	match w:
		Weapon.PULSE: return "PALM REPULSOR"
		Weapon.BEAM:  return "TWIN REPULSOR BEAM"
		Weapon.JETS:  return "FIRE JETS"
	return "IRON MAN"


## AI trigger: fires the selected AEGIS primary.
func try_fire() -> void:
	if cooldown > 0.0 or not _alive_and_armed_3d():
		return
	if _action != "" or _melee_action != "" or slam_diving:
		return
	match current_weapon:
		Weapon.BEAM:
			_arm_beam(get_physics_process_delta_time())
			cooldown = CD_BEAM + 0.015
		Weapon.JETS:
			_ai_jet_hold = 0.25
			cooldown = CD_JET + 0.02
		_:
			_fire_pulse()


# ── Geometry helpers ─────────────────────────────────────────────────────────
## Roster-driven targeting: opposite-parity team, any PID in the roster.
func _is_enemy_node(col) -> bool:
	if col == null or not (col is Node):
		return false
	var n := col as Node
	if n == _player or n.get("is_idle_clone") == true or n.get("_is_dead") == true:
		return false
	var pid = n.get("player_id")
	if pid == null:
		return false
	var tid := int(pid)
	return tid > 0 and tid != _self_pid() and (tid % 2) != (_self_pid() % 2)


func _target_pid_of(col) -> int:
	if col == null or not (col is Node):
		return 0
	var pid = (col as Node).get("player_id")
	return int(pid) if pid != null else 0


func _palm(side: int) -> Vector3:
	var jn: String = "hand_l" if side == 0 else "hand_r"
	var n = _joints.get(jn)
	if n != null and is_instance_valid(n) and n is Node3D:
		return (n as Node3D).global_transform * Vector3(0.0, -0.105, -0.018)
	var right: Vector3 = _player.global_transform.basis.x
	var fwd: Vector3 = -_player.global_transform.basis.z
	return _player.global_position + Vector3(0.0, 1.35, 0.0) + fwd * 0.45 + right * (0.3 if side == 1 else -0.3)


func _chest_pos() -> Vector3:
	var n = _joints.get("torso")
	if n != null and is_instance_valid(n) and n is Node3D:
		return (n as Node3D).global_transform * Vector3(0.0, 0.178, -0.22)
	return _player.global_position + Vector3(0.0, 1.32, 0.0)


func _shoulder(side: int) -> Vector3:
	var jn: String = "shoulder_l" if side == 0 else "shoulder_r"
	var n = _joints.get(jn)
	if n != null and is_instance_valid(n) and n is Node3D:
		return (n as Node3D).global_transform * Vector3(0.0, 0.05, 0.05)
	var right: Vector3 = _player.global_transform.basis.x
	return _player.global_position + Vector3(0.0, 1.52, 0.0) + right * (0.3 if side == 1 else -0.3)


func _cam_dir() -> Vector3:
	if _is_ai():
		var c = _player.get("ai_controller")
		if c and is_instance_valid(c) and c.has_method("get_virtual_input_3d"):
			var ai_inp: Dictionary = c.call("get_virtual_input_3d")
			var ad: Vector3 = ai_inp.get("aim_dir", Vector3.ZERO)
			if ad != Vector3.ZERO:
				return ad.normalized()
	var cam := _player.get_viewport().get_camera_3d()
	if cam:
		var cd: Vector3 = -cam.global_transform.basis.z
		if cd.length_squared() > 0.001:
			return cd.normalized()
	var fd: Vector3 = -_player.global_transform.basis.z
	return fd.normalized()


func _aim_point(max_range: float) -> Dictionary:
	var from: Vector3
	var dir: Vector3
	if _is_ai():
		from = _chest_pos()
		dir = _cam_dir()
		var h0 := _ray(from, from + dir * max_range)
		var pt0: Vector3 = from + dir * max_range
		if not h0.is_empty():
			pt0 = h0.get("position", pt0)
		return {"from": from, "dir": dir, "point": pt0, "hit": h0}
	var cam := _player.get_viewport().get_camera_3d()
	if cam:
		var sc: Vector2 = _player.get_viewport().get_visible_rect().size * 0.5
		from = cam.project_ray_origin(sc)
		dir = cam.project_ray_normal(sc)
		var h := _ray(from, from + dir * max_range)
		var pt: Vector3 = from + dir * max_range
		if not h.is_empty():
			pt = h.get("position", pt)
		return {"from": from, "dir": dir, "point": pt, "hit": h}
	from = _chest_pos()
	dir = _cam_dir()
	return {"from": from, "dir": dir, "point": from + dir * max_range, "hit": {}}


## ── Glue Wall cover (Blue's Free Fire-style Gloo Wall) ──────────────────────
func _self_pid() -> int:
	var pid = _player.get("player_id") if _player != null else null
	return int(pid) if pid != null else 1


func _glue_wall_of(col) -> Node:
	if col == null or not (col is Node):
		return null
	var n := col as Node
	if n.is_in_group("glue_walls_3d"):
		return n
	var p := n.get_parent()
	if p != null and p is Node and (p as Node).is_in_group("glue_walls_3d"):
		return p
	return null


## Ray test against cover: returns the Glue Wall the segment a->b runs into ({} if none).
func _glue_wall_on_segment(a: Vector3, b: Vector3) -> Dictionary:
	if _player == null or not _player.is_inside_tree():
		return {}
	var space := _player.get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.create(a, b)
	q.collision_mask = 1
	q.exclude = [_player.get_rid()]
	var r := space.intersect_ray(q)
	if r.is_empty():
		return {}
	if _glue_wall_of(r.get("collider")) == null:
		return {}
	return r


## Area attacks chew through enemy-side walls inside their blast.
func _damage_walls_near_segment(a: Vector3, b: Vector3, radius: float, dmg: float) -> void:
	if _player == null or not _player.is_inside_tree():
		return
	for w in _player.get_tree().get_nodes_in_group("glue_walls_3d"):
		if not is_instance_valid(w) or w.get("_ending") == true:
			continue
		if int(w.get("owner_pid")) == _self_pid():
			continue
		var c: Vector3 = (w as Node3D).global_position + Vector3(0.0, 1.2, 0.0)
		var cp: Vector3 = Geometry3D.get_closest_point_to_segment(c, a, b)
		if cp.distance_to(c) <= radius + 1.4:
			GameManager.combat_hit(_self_pid(), 0, 0.0, "wall", _player.global_position,
					int(w.get("wall_id")), dmg * WALL_DMG_SCALE * 0.6)


func _ray(from: Vector3, to: Vector3) -> Dictionary:
	var space := _player.get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.create(from, to)
	q.exclude = [_player.get_rid()]
	var r := space.intersect_ray(q)
	if r == null:
		return {}
	return r


func _enemies() -> Array:
	var out: Array = []
	if _player == null or not _player.is_inside_tree():
		return out
	var seen: Dictionary = {}
	for entry in NetworkManager.get_roster():
		var pid := int(entry.get("pid", 0))
		if pid <= 0 or (pid % 2) == (_self_pid() % 2):
			continue
		for n in _player.get_tree().get_nodes_in_group("p%d_body_3d" % pid):
			if is_instance_valid(n) and not seen.has(n) and _is_enemy_node(n):
				seen[n] = true
				out.append(n)
	return out


func _try_damage(hit: Dictionary, dmg: float, kind: String) -> bool:
	if hit.is_empty() or dmg <= 0.0:
		return false
	var col = hit.get("collider")
	if col != null and col is Node and (col as Node).get("is_idle_clone") == true:
		# Blue's idle clones are decoys: a hit pops the double, never its owner's HP.
		if (col as Node).has_method("_dispel_clone"):
			(col as Node).call("_dispel_clone")
		spawn_spark(hit.get("position", Vector3.ZERO), hit.get("normal", Vector3.UP))
		return false
	if _is_enemy_node(col):
		if GameManager:
			var hp: Vector3 = hit.get("position", Vector3.ZERO)
			GameManager.combat_hit(_self_pid(), _target_pid_of(col), dmg, kind, _player.global_position)
			spawn_blood(hp, hit.get("normal", Vector3.UP))
		return true
	# Glue Wall cover: the shot chips the wall's durability instead of passing through
	# (the owner's own wall only blocks - Free Fire: your wall blocks your shots too).
	var gw := _glue_wall_of(col)
	if gw != null:
		if int(gw.get("owner_pid")) != _self_pid():
			GameManager.combat_hit(_self_pid(), 0, 0.0, kind, _player.global_position,
					int(gw.get("wall_id")), dmg * WALL_DMG_SCALE)
		spawn_spark(hit.get("position", Vector3.ZERO), hit.get("normal", Vector3.UP))
		return true
	return false


## Fat-beam / explosion test: damages the enemy when its body is within `radius`
## of the segment a→b. Returns true when damage landed.
func _ray_proximity_damage(a: Vector3, b: Vector3, radius: float, dmg: float, kind: String) -> bool:
	# Glue Wall cover stops fat beams too: cut the beam at the first wall it meets so
	# nothing behind it is hit, and chip every enemy wall inside the blast radius.
	var wh := _glue_wall_on_segment(a, b)
	if not wh.is_empty():
		b = wh.get("position", b)
	_damage_walls_near_segment(a, b, radius, dmg)
	for e in _enemies():
		var n3 := e as Node3D
		if n3 == null:
			continue
		var base: Vector3 = n3.global_position
		var chest: Vector3 = base + Vector3(0.0, 1.15, 0.0)
		var belly: Vector3 = base + Vector3(0.0, 0.7, 0.0)
		var feet: Vector3 = base + Vector3(0.0, 0.3, 0.0)
		var cp: Vector3 = Geometry3D.get_closest_point_to_segment(chest, a, b)
		var bp: Vector3 = Geometry3D.get_closest_point_to_segment(belly, a, b)
		var fp: Vector3 = Geometry3D.get_closest_point_to_segment(feet, a, b)
		var best: Vector3 = cp
		var dist: float = cp.distance_to(chest)
		if bp.distance_to(belly) < dist:
			dist = bp.distance_to(belly)
			best = bp
		if fp.distance_to(feet) < dist:
			dist = fp.distance_to(feet)
			best = fp
		if dist <= radius:
			if GameManager:
				GameManager.combat_hit(_self_pid(), _target_pid_of(e), dmg, kind, _player.global_position)
				spawn_blood(best, Vector3.UP)
			return true
	return false


func _proximity_sphere(center: Vector3, radius: float, dmg: float, kind: String) -> bool:
	_damage_walls_near_segment(center, center, radius, dmg)
	for e in _enemies():
		var n3 := e as Node3D
		if n3 == null:
			continue
		var base: Vector3 = n3.global_position
		var chest: Vector3 = base + Vector3(0.0, 1.15, 0.0)
		var feet: Vector3 = base + Vector3(0.0, 0.3, 0.0)
		if chest.distance_to(center) <= radius or feet.distance_to(center) <= radius:
			if GameManager:
				GameManager.combat_hit(_self_pid(), _target_pid_of(e), dmg, kind, _player.global_position)
				spawn_blood(chest, (chest - center).normalized() if chest.distance_to(center) > 0.05 else Vector3.UP)
			return true
	return false


func _sync_face(point: Vector3) -> void:
	var flat: Vector3 = point - _player.global_position
	flat.y = 0.0
	if flat.length_squared() > 0.04 and _player.has_method("_sync_visual_yaw"):
		_player.call("_sync_visual_yaw", atan2(-flat.x, -flat.z))


func _suit_flash() -> void:
	var s = _player.get("_suit")
	if s and is_instance_valid(s) and s.has_method("flash_repulsor"):
		s.call("flash_repulsor")


func _cam() -> Camera3D:
	var cam := _player.get_viewport().get_camera_3d()
	if _is_ai():
		return null
	return cam


func _recoil(deg: float) -> void:
	var cam := _cam()
	if cam and cam.has_method("recoil_up"):
		cam.call("recoil_up", deg_to_rad(deg))


func _shake(amount: float) -> void:
	var cam := _cam()
	if cam and cam.has_method("shake_fire"):
		cam.call("shake_fire")


func _notify(text: String) -> void:
	if GameManager:
		GameManager.pop_weapon_name(_player_id, text)


func _cool_msg(label: String, key: String) -> void:
	_notify("%s  /  %.1fs" % [label, float(_cd.get(key, 0.0))])


# ── Palm Repulsor (LMB / AEGIS `shoot()` non-laser branch) ────────────────────
func _fire_pulse() -> void:
	_pulse_cd = CD_PULSE
	cooldown = CD_PULSE
	shoot_t = 0.2
	stats_shots += 1
	var a := _aim_point(weapon_range)
	var aim_pt: Vector3 = a.point
	var side: int = _hand
	_hand = 1 - _hand
	var twin: bool = (stats_shots % 3 == 0)
	var mz: Vector3 = _palm(side)
	_sync_face(aim_pt)
	var res := _shoot_from(mz, aim_pt, DMG_PULSE_TWIN if twin else DMG_PULSE, "pulse")
	draw_tracer(mz, res.pos, CYAN)
	if twin:
		var mz2: Vector3 = _palm(1 - side)
		draw_tracer(mz2, aim_pt, Color(0.85, 0.98, 1.0))
	_flash_light.global_position = mz
	_flash_light.light_color = CYAN
	_flash_light.light_energy = 6.0
	_suit_flash()
	_recoil(0.35 if not twin else 0.5)
	_shake(0.35)


func _shoot_from(muzzle: Vector3, point: Vector3, dmg: float, kind: String) -> Dictionary:
	var d: Vector3 = point - muzzle
	if d.length_squared() < 0.0001:
		d = _cam_dir()
	d = d.normalized()
	var dist: float = muzzle.distance_to(point) + 0.5
	var res := _ray(muzzle, muzzle + d * dist)
	var final_pos: Vector3 = muzzle + d * dist
	if not res.is_empty():
		final_pos = res.get("position", final_pos)
		if not _try_damage(res, dmg, kind):
			spawn_spark(final_pos, res.get("normal", Vector3.UP))
	return {"hit": res, "pos": final_pos, "dir": d}


# ── Twin Repulsor Beam (RMB / AEGIS laser branch) ────────────────────────────
func _arm_beam(delta: float) -> void:
	if _action != "" or _melee_action != "":
		_beam_mi.visible = false
		return
	var a := _aim_point(weapon_range)
	var mz: Vector3 = _palm(_hand)
	var to: Vector3 = a.point - mz
	if to.length_squared() < 0.0001:
		to = _cam_dir()
	var dir: Vector3 = to.normalized()
	var dist: float = mz.distance_to(a.point) + 0.5
	var res := _ray(mz, mz + dir * dist)
	var endp: Vector3 = mz + dir * dist
	if not res.is_empty():
		endp = res.get("position", endp)
	_place_rod(_beam_mi, mz, endp, 0.05 + 0.015 * sin(_t * 60.0))
	_flash_light.global_position = mz
	_flash_light.light_color = CYAN
	_flash_light.light_energy = 3.5
	_beam_cd -= delta
	if _beam_cd <= 0.0:
		_beam_cd = CD_BEAM
		_hand = 1 - _hand
		_sync_face(a.point)
		if not _try_damage(res, DMG_BEAM, "beam"):
			if not res.is_empty():
				spawn_spark(endp, res.get("normal", Vector3.UP))
		_suit_flash()
		_recoil(0.12)


# ── Fire Jets (3 hold / AEGIS `flame`) ───────────────────────────────────────
func _arm_flame(delta: float, allowed: bool) -> void:
	if _jet_on and (not _ctrl_flame or not allowed or _jet_t >= 3.1):
		_jet_on = false
		_cd["flame"] = 2.45 if _jet_t > 2.0 else 0.61
	if not _jet_on:
		if not (_ctrl_flame and allowed and float(_cd["flame"]) <= 0.0):
			return
		_jet_on = true
		_jet_t = 0.0
		_jet_cd = 0.0
		shoot_t = 0.3
		_notify("FIRE JETS")
	_jet_t += delta
	var a := _aim_point(JET_RANGE)
	var center: Vector3 = (_palm(0) + _palm(1)) * 0.5
	var dir: Vector3 = a.point - center
	if dir.length_squared() < 0.01:
		dir = _cam_dir()
	dir = dir.normalized()
	_sync_face(center + dir * 4.0)
	var res := _ray(center, center + dir * JET_RANGE)
	var endp: Vector3 = center + dir * JET_RANGE
	if not res.is_empty():
		endp = res.get("position", endp)
	_place_rod(_jet_mis[0], _palm(0), endp, 0.20 + 0.06 * sin(_t * 51.0))
	_place_rod(_jet_mis[1], _palm(1), endp, 0.20 + 0.06 * sin(_t * 47.0 + 1.3))
	_flash_light.global_position = center + dir * 1.2
	_flash_light.light_color = JET_COL
	_flash_light.light_energy = 7.0 + 1.5 * sin(_t * 51.0)
	_suit_flash()
	_jet_cd -= delta
	if _jet_cd <= 0.0:
		_jet_cd = CD_JET
		var landed: bool = _try_damage(res, DMG_JET, "flame")
		if not landed:
			_ray_proximity_damage(center, endp, 0.95, DMG_JET, "flame")


# ── Specials dispatcher ──────────────────────────────────────────────────────
func _handle_press(p: String) -> void:
	match p:
		"chest":
			_try_special("chest", "CORE BURST")
		"salvo":
			_try_special("salvo", "SHOULDER SALVO")
		"sweep":
			_try_special("sweep", "SOLAR SWEEP")
		"fracture":
			_try_special("fracture", "FRACTURE")
		"shock":
			if float(_cd["shock"]) > 0.0 or float(_cd["slam"]) > 0.0:
				_cool_msg("SHOCK WAVE", "shock")
				return
			if not _can_act():
				return
			_cd["shock"] = CD_SHOCK
			_cd["slam"] = CD_SHOCK
			_shockwave()
		"slam":
			if float(_cd["slam"]) > 0.0:
				_cool_msg("DIVE SLAM", "slam")
				return
			if not bool(_player.get("_flying")):
				_notify("DIVE SLAM — FLY FIRST (R)")
				return
			if not _can_act():
				return
			slam_diving = true
			_cd["slam"] = CD_SHOCK
			_cd["shock"] = CD_SHOCK
			shoot_t = 0.4
			_notify("DIVE SLAM")
		"bomb":
			if float(_cd["bomb"]) > 0.0:
				return
			_cd["bomb"] = 0.85
			throw_bomb()


func _can_act() -> bool:
	return _action == "" and _melee_action == "" and not slam_diving


func _try_special(name: String, label: String) -> void:
	if float(_cd[name]) > 0.0:
		_cool_msg(label, name)
		return
	if not _can_act():
		return
	_action = name
	_action_t = 0.0
	_tick_acc = 0.0
	_chest_fired = false
	_salvo_i = 0
	_sweep_hit = false
	_fracture_done = false
	match name:
		"chest":
			_action_dur = 1.1
			_cd["chest"] = CD_CHEST
		"salvo":
			_action_dur = 1.25
			_cd["salvo"] = CD_SALVO
		"sweep":
			_action_dur = 1.65
			_cd["sweep"] = CD_SWEEP
		"fracture":
			_action_dur = 0.62
			_cd["fracture"] = CD_FRACTURE
	shoot_t = 0.5
	_notify(label)


func _tick_action(delta: float) -> void:
	if _action == "":
		return
	_action_t += delta
	var ph: float = clampf(_action_t / _action_dur, 0.0, 1.0)
	match _action:
		"chest":
			_tick_chest(ph, delta)
		"salvo":
			_tick_salvo(ph)
		"sweep":
			_tick_sweep(ph)
		"fracture":
			_tick_fracture()
	if _action_t >= _action_dur:
		_end_action()


func _end_action() -> void:
	_action = ""
	_action_t = 0.0
	_core_mi.visible = false
	_charge_mi.visible = false
	_sweep_mis[0].visible = false
	_sweep_mis[1].visible = false


# ── Core Burst (1 / AEGIS `chest`, specials.js) ──────────────────────────────
func _tick_chest(ph: float, delta: float) -> void:
	var a := _aim_point(80.0)
	var origin: Vector3 = _chest_pos()
	var dir: Vector3 = a.point - origin
	if dir.length_squared() < 0.01:
		dir = _cam_dir()
	dir = dir.normalized()
	_sync_face(origin + dir * 5.0)
	if ph < 0.42:
		var f: float = clampf(ph / 0.42, 0.0, 1.0)
		_charge_mi.visible = true
		_charge_mi.global_position = origin
		_charge_mi.scale = Vector3.ONE * (0.07 + 0.24 * f)
		_flash_light.global_position = origin
		_flash_light.light_color = CORE_COL
		_flash_light.light_energy = 2.0 + 7.0 * f
		_core_mi.visible = false
		_suit_flash()
		return
	var u: float = clampf((ph - 0.42) / 0.36, 0.0, 1.0)
	if u >= 1.0:
		_core_mi.visible = false
		return
	if not _chest_fired:
		_chest_fired = true
		_shake(1.0)
		spawn_ring(origin, CORE_COL, 3.0)
		_hit_flash(origin + dir * 0.6, CORE_COL, 9.0)
	var res := _ray(origin, origin + dir * 80.0)
	var endp: Vector3 = origin + dir * 80.0
	if not res.is_empty():
		endp = res.get("position", endp)
	var width: float = (0.30 + 0.06 * sin(_t * 93.0)) * (1.0 - pow(u, 4.0))
	_place_rod(_core_mi, origin, endp, maxf(0.03, width))
	_flash_light.global_position = origin + dir * 0.6
	_flash_light.light_color = CORE_COL
	_flash_light.light_energy = 16.0 * (1.0 - u * 0.5)
	_suit_flash()
	_tick_acc -= delta
	if _tick_acc <= 0.0:
		_tick_acc = CHEST_TICK
		var landed: bool = _try_damage(res, DMG_CHEST, "chest")
		if not landed:
			landed = _ray_proximity_damage(origin, endp, 1.0, DMG_CHEST, "chest")
		if not landed and not res.is_empty():
			spawn_spark(endp, res.get("normal", Vector3.UP))


# ── Shoulder Salvo (2 / AEGIS `salvo`) ───────────────────────────────────────
func _tick_salvo(ph: float) -> void:
	while _salvo_i < SALVO_COUNT and ph >= 0.35 + float(_salvo_i) * 0.066:
		_launch_rocket(_salvo_i)
		_salvo_i += 1


func _launch_rocket(i: int) -> void:
	var a := _aim_point(60.0)
	var side: int = i % 2
	var muzzle: Vector3 = _shoulder(side)
	var sgn: float = 1.0 if side == 1 else -1.0
	var dir0: Vector3 = a.dir
	var lat: Vector3 = Vector3(dir0.z, 0.0, -dir0.x)
	if lat.length_squared() < 0.001:
		lat = Vector3.RIGHT
	lat = lat.normalized()
	var goal: Vector3 = a.point
	var aimed_enemy: bool = false
	var ahit = a.get("hit", {})
	if ahit is Dictionary and not (ahit as Dictionary).is_empty():
		var acol = (ahit as Dictionary).get("collider")
		if _is_enemy_node(acol):
			aimed_enemy = true
	if not aimed_enemy:
		# AEGIS: only fan the rockets out when the reticle is not on an enemy.
		goal = a.point + lat * sgn * (0.8 + float(i) * 0.45) + Vector3.UP * (float(i % 3) - 1.0) * 0.45
	var dir: Vector3 = goal - muzzle
	if dir.length_squared() < 0.01:
		dir = dir0
	dir = dir.normalized()
	var node: Node3D = _mk_rocket()
	node.global_position = muzzle
	node.look_at(muzzle + dir, Vector3.UP if absf(dir.y) < 0.95 else Vector3.RIGHT)
	_rockets.append({"node": node, "pos": muzzle, "vel": dir * 15.0, "goal": goal, "age": 0.0})
	_hit_flash(muzzle, Color(1.0, 0.72, 0.35), 5.0)
	_flash_light.global_position = muzzle
	_flash_light.light_color = Color(1.0, 0.72, 0.35)
	_flash_light.light_energy = 6.0
	_shake(0.3)


func _mk_rocket() -> Node3D:
	var n := Node3D.new()
	var mi := MeshInstance3D.new()
	var cap := CapsuleMesh.new()
	cap.radius = 0.05
	cap.height = 0.55
	cap.radial_segments = 8
	cap.rings = 2
	mi.mesh = cap
	mi.material_override = _rocket_mat
	mi.rotation_degrees = Vector3(90.0, 0.0, 0.0)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	n.add_child(mi)
	var tail := MeshInstance3D.new()
	var cone := CylinderMesh.new()
	cone.top_radius = 0.0
	cone.bottom_radius = 0.085
	cone.height = 0.75
	cone.radial_segments = 8
	cone.rings = 1
	tail.mesh = cone
	tail.material_override = _rocket_tail_mat
	tail.position = Vector3(0.0, 0.0, 0.62)
	tail.rotation_degrees = Vector3(-90.0, 0.0, 0.0)
	tail.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	n.add_child(tail)
	_player.get_tree().root.add_child(n)
	return n


func _tick_rockets(delta: float) -> void:
	var i: int = 0
	while i < _rockets.size():
		var r: Dictionary = _rockets[i]
		var age: float = float(r.age) + delta
		r["age"] = age
		var pos: Vector3 = r.pos
		var goal: Vector3 = r.goal
		var to: Vector3 = goal - pos
		var meters: float = to.length()
		var vel: Vector3 = r.vel
		if age > 0.071:
			var want_speed: float = minf(46.0, 22.0 + 40.0 * age)
			var want: Vector3 = (to / meters) * want_speed if meters > 0.01 else vel
			vel = vel.lerp(want, 1.0 - exp(-delta * 17.0))
		r["vel"] = vel
		var axis: Vector3 = vel.normalized() if vel.length_squared() > 0.0001 else Vector3.FORWARD
		var travel: float = vel.length() * delta
		var res := _ray(pos, pos + axis * (travel + 0.13))
		var explode_at: Vector3 = pos + axis * travel
		var do_explode: bool = false
		var hit_enemy: bool = false
		if not res.is_empty():
			explode_at = res.get("position", explode_at)
			do_explode = true
			hit_enemy = _try_damage(res, DMG_SALVO, "salvo")
		elif age > 3.1:
			do_explode = true
		elif meters < travel + 0.14 and age > 0.1:
			explode_at = goal
			do_explode = true
		if do_explode:
			spawn_ring(explode_at, Color(1.0, 0.6, 0.25), 1.8)
			spawn_spark(explode_at, Vector3.UP)
			_hit_flash(explode_at, Color(1.0, 0.62, 0.28), 2.0)
			if not hit_enemy:
				_ray_proximity_damage(explode_at, explode_at + Vector3(0.0, 0.01, 0.0), 1.5, DMG_SALVO, "salvo")
			var node = r.get("node")
			if node != null and is_instance_valid(node):
				(node as Node).queue_free()
			_rockets.remove_at(i)
			continue
		var np: Vector3 = pos + axis * travel
		r["pos"] = np
		var n3 = r.get("node")
		if n3 != null and is_instance_valid(n3):
			(n3 as Node3D).global_position = np
			(n3 as Node3D).look_at(np + axis, Vector3.UP if absf(axis.y) < 0.95 else Vector3.RIGHT)
		i += 1


# ── Solar Sweep (4 / AEGIS `sweep`, specials.js) ─────────────────────────────
func _tick_sweep(ph: float) -> void:
	var ph_start: float = 0.235
	var ph_end: float = 0.862
	var a := _aim_point(40.0)
	var base: Vector3 = a.dir
	base.y = 0.0
	if base.length_squared() < 0.001:
		base = _cam_dir()
		base.y = 0.0
	if base.length_squared() < 0.001:
		base = Vector3.FORWARD
	base = base.normalized()
	_sync_face(_player.global_position + base * 5.0)
	var base_ang: float = atan2(base.x, base.z)
	var charge: float = smoothstep(0.035, ph_start, ph) * (1.0 - smoothstep(ph_end, 0.94, ph))
	if charge > 0.0 and ph < ph_start:
		for side in range(2):
			var mzp: Vector3 = _palm(side)
			_charge_mi.visible = true
			_charge_mi.global_position = mzp
			_charge_mi.scale = Vector3.ONE * (0.05 + 0.10 * charge)
			_flash_light.global_position = mzp
			_flash_light.light_color = SWEEP_COL
			_flash_light.light_energy = 4.0 * charge
			_suit_flash()
	if ph < ph_start or ph > ph_end:
		return
	var f: float = clampf((ph - ph_start) / (ph_end - ph_start), 0.0, 1.0)
	for side in range(2):
		var sgn: float = 1.0 if side == 1 else -1.0
		var mz: Vector3 = _palm(side)
		var ang: float = base_ang + sgn * lerpf(-1.15, 1.15, f)
		var endp: Vector3 = mz + Vector3(sin(ang), -0.05, cos(ang)).normalized() * 32.0
		for k in range(3):
			var ang_k: float = ang + sgn * (float(k) - 1.0) * 0.05
			var dd: Vector3 = Vector3(sin(ang_k), -0.05, cos(ang_k)).normalized()
			var r2 := _ray(mz, mz + dd * 32.0)
			if not r2.is_empty():
				if k == 1:
					endp = r2.get("position", endp)
				if not _sweep_hit:
					if _try_damage(r2, DMG_SWEEP, "sweep"):
						_sweep_hit = true
			if not _sweep_hit:
				if _ray_proximity_damage(mz, mz + dd * 32.0, 0.6, DMG_SWEEP, "sweep"):
					_sweep_hit = true
		_place_rod(_sweep_mis[side], mz, endp, 0.085 + 0.02 * sin(_t * 71.0 + float(side) * 1.3))
		_hit_flash(endp, Color(1.0, 0.53, 0.36), 1.2)
	_flash_light.global_position = (_palm(0) + _palm(1)) * 0.5
	_flash_light.light_color = SWEEP_COL
	_flash_light.light_energy = 6.0
	_suit_flash()


# ── Fracture (X / AEGIS `fracture` + activateRift) ───────────────────────────
func _tick_fracture() -> void:
	var elapsed: float = _action_t
	if elapsed < 0.31:
		for side in range(2):
			var mzp: Vector3 = _palm(side)
			_charge_mi.visible = true
			_charge_mi.global_position = mzp
			_charge_mi.scale = Vector3.ONE * (0.06 + elapsed * 0.32)
			_flash_light.global_position = mzp
			_flash_light.light_color = FRACT_COL
			_flash_light.light_energy = 6.0 + elapsed * 20.0
		_suit_flash()
		return
	if _fracture_done:
		return
	_fracture_done = true
	var a := _aim_point(60.0)
	var mz0: Vector3 = _palm(0)
	var mz1: Vector3 = _palm(1)
	var dir: Vector3 = a.point - mz0
	if dir.length_squared() < 0.01:
		dir = _cam_dir()
	dir = dir.normalized()
	draw_tracer(mz0, a.point, FRACT_COL)
	draw_tracer(mz1, a.point, FRACT_COL)
	var res := _ray(mz0, mz0 + dir * 70.0)
	var impact: Vector3 = a.point
	var normal: Vector3 = Vector3.UP
	if not res.is_empty():
		impact = res.get("position", impact)
		normal = res.get("normal", Vector3.UP)
	spawn_ring(impact, FRACT_COL, FRACTURE_RADIUS)
	_hit_flash(impact, FRACT_COL, 12.0)
	spawn_spark(impact, normal)
	_shake(1.0)
	if not _try_damage(res, DMG_FRACTURE, "fracture"):
		_ray_proximity_damage(impact, impact + Vector3(0.0, 0.01, 0.0), FRACTURE_RADIUS, DMG_FRACTURE, "fracture")
	for e in _enemies():
		var n3 := e as Node3D
		if n3 and n3.global_position.distance_to(impact) <= FRACTURE_RADIUS + 0.5 and e is CharacterBody3D:
			var push: Vector3 = n3.global_position - impact
			push.y = 0.0
			if push.length_squared() > 0.01:
				(e as CharacterBody3D).velocity += push.normalized() * 5.0 + Vector3(0.0, 2.0, 0.0)


# ── Shock Wave (Q) ───────────────────────────────────────────────────────────
func _shockwave() -> void:
	_notify("SHOCK WAVE")
	var center: Vector3 = _player.global_position + Vector3(0.0, 1.0, 0.0)
	spawn_ring(center, CORE_COL, SHOCK_RADIUS)
	_hit_flash(center, CORE_COL, 9.0)
	_shake(1.0)
	shoot_t = 0.35
	_suit_flash()
	_ray_proximity_damage(center, center + Vector3(0.0, 0.01, 0.0), SHOCK_RADIUS, DMG_SHOCK, "shock")
	for e in _enemies():
		var n3 := e as Node3D
		if n3 == null:
			continue
		var d: Vector3 = n3.global_position - _player.global_position
		if Vector2(d.x, d.z).length() <= SHOCK_RADIUS + 0.5 and e is CharacterBody3D:
			var push: Vector3 = Vector3(d.x, 0.0, d.z)
			if push.length_squared() > 0.01:
				(e as CharacterBody3D).velocity += push.normalized() * 6.0 + Vector3(0.0, 1.2, 0.0)


# ── Dive Slam (E in flight) ──────────────────────────────────────────────────
func slam_impact() -> void:
	slam_diving = false
	_notify("DIVE SLAM")
	var center: Vector3 = _player.global_position + Vector3(0.0, 0.5, 0.0)
	spawn_ring(center, CORE_COL, SLAM_RADIUS)
	_hit_flash(center, CORE_COL, 11.0)
	_shake(1.0)
	shoot_t = 0.35
	_suit_flash()
	_ray_proximity_damage(center, center + Vector3(0.0, 0.01, 0.0), SLAM_RADIUS, DMG_SLAM, "slam")


# ── Melee combo (F / AEGIS pilot-actions.js combo) ───────────────────────────
func do_melee(_rig: Node3D, force_upper: bool = false) -> void:
	if _action != "" or slam_diving:
		return
	var i: int = _melee_chain if _melee_chain_life > 0.0 else 0
	var upper: bool = (i == 2) and (force_upper or (GameManager and GameManager.is_bound_pressed("p1_up")))
	_melee_idx = 3 if upper else i
	_melee_action = ["jab", "cross", "kick", "uppercut"][_melee_idx]
	_melee_t = 0.0
	_melee_delivered = false
	shoot_t = 0.45
	_notify(["JAB", "CROSS", "KICK", "UPPERCUT"][_melee_idx])
	_suit_flash()


func _tick_melee(delta: float) -> void:
	if _melee_action == "":
		return
	_melee_t += delta
	var dur: float = float(MELEE_DUR[_melee_idx])
	if not _melee_delivered and _melee_t >= dur * 0.48:
		_melee_delivered = true
		_melee_strike()
	if _melee_t >= dur:
		_melee_action = ""
		_melee_chain = (_melee_chain + 1) % 3
		_melee_chain_life = 0.94


func _melee_strike() -> void:
	var idx: int = _melee_idx
	var reach: float = 2.1 if idx >= 2 else 1.6
	var origin: Vector3 = _player.global_position + Vector3(0.0, 1.2, 0.0)
	var dir: Vector3 = _cam_dir()
	dir.y = 0.0
	if dir.length_squared() < 0.001:
		dir = -_player.global_transform.basis.z
	dir = dir.normalized()
	_sync_face(origin + dir * 3.0)
	var res := _ray(origin, origin + dir * (reach + 1.0))
	var landed: bool = _try_damage(res, float(MELEE_DMG[idx]), "melee")
	if not landed:
		for e in _enemies():
			var n3 := e as Node3D
			if n3 == null:
				continue
			var ec: Vector3 = n3.global_position + Vector3(0.0, 1.0, 0.0)
			var to: Vector3 = ec - origin
			to.y = 0.0
			if to.length() <= reach + 0.55 and to.normalized().dot(dir) > 0.4:
				if GameManager:
					GameManager.combat_hit(_self_pid(), _target_pid_of(e), float(MELEE_DMG[idx]), "melee", _player.global_position)
					spawn_blood(ec, -dir)
				landed = true
				if idx == 3 and e is CharacterBody3D:
					(e as CharacterBody3D).velocity += Vector3(0.0, 5.0, 0.0) - dir * 2.0
				break
	if landed:
		_hit_flash(origin + dir * reach, CORE_COL, 2.0 if idx >= 2 else 1.0)
		spawn_ring(origin + dir * reach, CORE_COL, 1.9 if idx >= 2 else 1.0)
		_shake(0.8 if idx >= 2 else 0.3)
	elif not res.is_empty():
		spawn_spark(res.get("position", origin), res.get("normal", Vector3.UP))


# ── Boost Ram (AEGIS patrol ram) ─────────────────────────────────────────────
func _tick_ram() -> void:
	if _ram_cd > 0.0 or not _alive_and_armed_3d():
		return
	if not bool(_player.get("_flying")) or not bool(_player.get("_boosting")):
		return
	var spd: float = Vector2(_player.velocity.x, _player.velocity.z).length()
	if spd < 8.5:
		return
	for e in _enemies():
		var n3 := e as Node3D
		if n3 == null:
			continue
		var d: Vector3 = n3.global_position - _player.global_position
		if Vector2(d.x, d.z).length() <= 2.0 and absf(d.y) <= 1.8:
			_ram_cd = RAM_CD
			var at: Vector3 = n3.global_position + Vector3(0.0, 1.0, 0.0)
			if GameManager:
				GameManager.combat_hit(_self_pid(), _target_pid_of(e), DMG_RAM, "ram", _player.global_position)
				spawn_blood(at, -d.normalized())
				_notify("RAM")
			_hit_flash(at, CORE_COL, 2.4)
			spawn_ring(at, CORE_COL, 2.2)
			_shake(0.9)
			break


# ── C4 sticky bomb (legacy Di-Wall weapon, kept on T; G detonates) ───────────
func throw_bomb() -> void:
	shoot_t = 0.3
	grenade_cd = 1.0
	var cam_fwd: Vector3 = _cam_dir()
	var spawn_pos: Vector3 = _player.global_position + Vector3.UP * 1.4 + cam_fwd * 0.6
	var vel: Vector3 = cam_fwd * 18.0 + Vector3(0.0, 7.5, 0.0)
	var ang: Vector3 = Vector3(randf_range(-14.0, 14.0), randf_range(-8.0, 8.0), randf_range(-14.0, 14.0))
	_notify("C4 STICKY BOMB")
	if GameManager:
		GameManager.spawn_bomb_networked(spawn_pos, vel, ang, _player_id)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_net_throw_bomb(spawn_pos: Vector3, vel: Vector3, ang: Vector3, pid: int) -> void:
	_spawn_bomb_instance(spawn_pos, vel, ang, pid)


func _spawn_bomb_instance(spawn_pos: Vector3, vel: Vector3, ang: Vector3, pid: int) -> void:
	var bomb := RigidBody3D.new()
	bomb.contact_monitor = true
	bomb.max_contacts_reported = 4
	var cs := CollisionShape3D.new()
	var bshp := BoxShape3D.new()
	bshp.size = Vector3(0.2, 0.12, 0.3)
	cs.shape = bshp
	bomb.add_child(cs)
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(0.2, 0.12, 0.3)
	var bmat := StandardMaterial3D.new()
	bmat.albedo_color = Color(0.2, 0.22, 0.25)
	bmat.roughness = 0.7
	bm.material = bmat
	mi.mesh = bm
	bomb.add_child(mi)
	var strip := MeshInstance3D.new()
	var sm := BoxMesh.new()
	sm.size = Vector3(0.21, 0.03, 0.1)
	var smat := StandardMaterial3D.new()
	smat.albedo_color = Color(0.95, 0.15, 0.1)
	smat.emission_enabled = true
	smat.emission = Color(0.95, 0.15, 0.1)
	smat.emission_energy_multiplier = 1.5
	sm.material = smat
	strip.position = Vector3(0, 0.05, 0)
	bomb.add_child(strip)
	var led := OmniLight3D.new()
	led.name = "LEDLight"
	led.light_color = Color(1.0, 0.1, 0.1)
	led.light_energy = 3.0
	led.omni_range = 2.5
	bomb.add_child(led)
	_attach_bomb_script(bomb)
	_player.get_tree().root.add_child(bomb)
	bomb.global_position = spawn_pos
	bomb.linear_velocity = vel
	bomb.angular_velocity = ang


func _attach_bomb_script(bomb: RigidBody3D) -> void:
	bomb.set_script(preload("res://Scripts/Bomb.gd"))
	bomb.set_process(true)
	bomb.set("owner_id", _player_id)


# ── Effect helpers ───────────────────────────────────────────────────────────
func _hit_flash(pos: Vector3, col: Color, energy: float) -> void:
	if _player == null or not _player.is_inside_tree():
		return
	var l := OmniLight3D.new()
	l.light_color = col
	l.light_energy = energy
	l.omni_range = 4.0 + energy * 1.2
	_player.get_tree().root.add_child(l)
	l.global_position = pos
	var tw := l.create_tween()
	tw.tween_property(l, "light_energy", 0.0, 0.3)
	tw.tween_callback(l.queue_free)


func spawn_ring(pos: Vector3, col: Color, radius: float) -> void:
	if _player == null or not _player.is_inside_tree():
		return
	var mi := MeshInstance3D.new()
	var tor := TorusMesh.new()
	tor.inner_radius = 0.88
	tor.outer_radius = 1.0
	tor.rings = 40
	tor.ring_segments = 8
	mi.mesh = tor
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(col.r, col.g, col.b, 0.85)
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	mat.emission_enabled = true
	mat.emission = col
	mat.emission_energy_multiplier = 3.0
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_player.get_tree().root.add_child(mi)
	mi.global_position = pos
	mi.scale = Vector3(0.2, 1.0, 0.2)
	var tw := mi.create_tween().set_parallel(true)
	tw.tween_property(mi, "scale", Vector3(radius, 1.0, radius), 0.38).set_ease(Tween.EASE_OUT)
	tw.tween_property(mat, "albedo_color", Color(col.r, col.g, col.b, 0.0), 0.38)
	tw.chain().tween_callback(mi.queue_free)


func spawn_blood(pos: Vector3, normal: Vector3) -> void:
	if _player == null or not _player.is_inside_tree():
		return
	var p := CPUParticles3D.new()
	p.emitting = false
	p.one_shot = true
	p.amount = 40
	p.lifetime = 0.5
	p.explosiveness = 0.95
	var mesh := SphereMesh.new()
	mesh.radius = 0.035
	mesh.height = 0.07
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.6, 0.95, 1.0)
	mat.emission_enabled = true
	mat.emission = Color(0.4, 0.85, 1.0)
	mat.emission_energy_multiplier = 2.5
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mesh.material = mat
	p.mesh = mesh
	p.direction = normal if normal.length_squared() > 0.01 else Vector3.UP
	p.spread = 55.0
	p.initial_velocity_min = 4.0
	p.initial_velocity_max = 13.0
	p.gravity = Vector3(0, -10, 0)
	p.damping_min = 3.0
	p.damping_max = 6.0
	_player.get_tree().root.add_child(p)
	p.global_position = pos
	p.emitting = true
	_player.get_tree().create_timer(1.0).timeout.connect(p.queue_free)


func spawn_spark(pos: Vector3, normal: Vector3) -> void:
	if _player == null or not _player.is_inside_tree():
		return
	var p := CPUParticles3D.new()
	p.emitting = false
	p.one_shot = true
	p.amount = 16
	p.lifetime = 0.3
	p.explosiveness = 0.95
	var mesh := SphereMesh.new()
	mesh.radius = 0.02
	mesh.height = 0.04
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(1.0, 0.85, 0.35)
	mat.emission_enabled = true
	mat.emission = Color(1.0, 0.8, 0.3)
	mat.emission_energy_multiplier = 3.0
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mesh.material = mat
	p.mesh = mesh
	p.direction = normal if normal.length_squared() > 0.01 else Vector3.UP
	p.spread = 45.0
	p.initial_velocity_min = 3.0
	p.initial_velocity_max = 9.0
	p.gravity = Vector3(0, -8, 0)
	_player.get_tree().root.add_child(p)
	p.global_position = pos
	p.emitting = true
	_player.get_tree().create_timer(0.6).timeout.connect(p.queue_free)


func draw_tracer(start: Vector3, end: Vector3, col: Color = Color(0.55, 0.95, 1.0)) -> void:
	if _player == null or not _player.is_inside_tree():
		return
	var mi := MeshInstance3D.new()
	var cyl := CylinderMesh.new()
	cyl.top_radius = 0.022
	cyl.bottom_radius = 0.022
	cyl.height = 1.5
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(col.r, col.g, col.b, 0.9)
	mat.emission_enabled = true
	mat.emission = col
	mat.emission_energy_multiplier = 4.5
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	cyl.material = mat
	mi.mesh = cyl
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_player.get_tree().root.add_child(mi)
	mi.global_position = start
	if start.distance_squared_to(end) > 0.01:
		var dir: Vector3 = (end - start).normalized()
		var up_vec: Vector3 = Vector3.UP if absf(dir.dot(Vector3.UP)) < 0.99 else Vector3.RIGHT
		mi.look_at(end, up_vec)
		mi.rotate_object_local(Vector3.RIGHT, PI / 2.0)
	var travel: float = clampf(start.distance_to(end) / 300.0, 0.01, 0.4)
	var tw := _player.create_tween()
	tw.tween_property(mi, "global_position", end, travel)
	tw.tween_callback(mi.queue_free)
