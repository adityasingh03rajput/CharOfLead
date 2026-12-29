extends Node
## GameManager.gd (Autoload) — the single brain of Di-Wall.
## Owns the random dimension-swap timer AND the shared, cross-dimension health
## so damage dealt in either State persists through swaps. Everything else
## listens; nothing else decides.

# --- Dimension state ---
# is_3d_mode == true  -> State A (3D Ground-Walk. Red Soldier is powerful.)
# is_3d_mode == false -> State B (2D Wall-Walk.   Blue AEGIS 2D kit is powerful.)
signal mode_changed(is_3d_mode)
signal swap_incoming(next_is_3d_mode)   # fired warning_lead_time before a swap

# --- Combat / shared health ---
signal health_changed(player_id, current, maximum)
signal player_died(player_id)
signal game_over(winner_id)
signal damage_dealt(target_id: int, amount: float)
signal weapon_changed(pid: int, weapon_name: String)
signal bomb_spawned(spawn_pos: Vector3, vel: Vector3, ang: Vector3, pid: int)
signal bomb_exploded(bomb_node: Node)


func spawn_bomb_networked(spawn_pos: Vector3, vel: Vector3, ang: Vector3, pid: int) -> void:
	bomb_spawned.emit(spawn_pos, vel, ang, pid)
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online:
		rpc("_rpc_sync_spawn_bomb", spawn_pos, vel, ang, pid)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_sync_spawn_bomb(spawn_pos: Vector3, vel: Vector3, ang: Vector3, pid: int) -> void:
	if not is_inside_tree(): return
	bomb_spawned.emit(spawn_pos, vel, ang, pid)

@export var min_swap_time: float = 15.0
@export var max_swap_time: float = 45.0
@export var warning_lead_time: float = 3.0
@export var max_health: float = 100.0

var is_3d_mode: bool = true

# Stubs consumed by MainMenu.gd; online PvP ignores ai_mode entirely.
var ai_mode:       bool = false
var ai_plays_as:   int  = 0
var ai_difficulty: int  = 1

# Chosen on the launch screen. Main.gd uses this index to build the same
# layout in both dimensions; NetworkManager forwards it to online guests.
var selected_map: int = 0
const MAP_NAMES := ["CROSSFIRE", "CITADEL", "SWITCHBACK"]


func get_map_name() -> String:
	return MAP_NAMES[clampi(selected_map, 0, MAP_NAMES.size() - 1)]

var timer: Timer
var _warning_timer: Timer
var _warned_this_cycle: bool = false

var _health: Dictionary = {1: 100.0, 2: 100.0}
var _is_over: bool = false


func _ready() -> void:
	randomize()
	process_mode = Node.PROCESS_MODE_ALWAYS  # never freeze the swap brain

	_health = {1: max_health, 2: max_health}

	timer = Timer.new()
	timer.one_shot = true
	timer.timeout.connect(_on_timer_timeout)
	add_child(timer)

	_warning_timer = Timer.new()
	_warning_timer.one_shot = true
	_warning_timer.timeout.connect(_on_warning_timeout)
	add_child(_warning_timer)

	_start_random_timer()


func restart() -> void:
	_is_over = false
	_health = {1: max_health, 2: max_health}
	is_3d_mode = true
	timer.stop()
	_warning_timer.stop()
	get_tree().reload_current_scene()
	_start_random_timer()


func _start_random_timer() -> void:
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online and not nm.is_host:
		timer.stop()
		_warning_timer.stop()
		return

	_warned_this_cycle = false
	var next_interval: float = randf_range(min_swap_time, max_swap_time)
	timer.start(next_interval)

	var warn_at: float = next_interval - warning_lead_time
	if warn_at > 0.0:
		_warning_timer.start(warn_at)


func _on_warning_timeout() -> void:
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online and not nm.is_host:
		return
	if _warned_this_cycle:
		return
	_warned_this_cycle = true
	swap_incoming.emit(not is_3d_mode)
	if nm and nm.is_online:
		rpc("_rpc_sync_warning", not is_3d_mode)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_sync_warning(next_is_3d: bool) -> void:
	if not is_inside_tree(): return
	_warned_this_cycle = true
	swap_incoming.emit(next_is_3d)


func _on_timer_timeout() -> void:
	swap_dimension()


## Flip the active dimension. Public so a debug key can force it.
## Online: only the host triggers the swap; the result is RPC'd to the client.
func swap_dimension() -> void:
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online and not nm.is_host:
		return
	is_3d_mode = not is_3d_mode
	mode_changed.emit(is_3d_mode)
	_play_state_change_cues(is_3d_mode)
	_warned_this_cycle = false
	if nm and nm.is_online:
		rpc("_rpc_sync_swap", is_3d_mode)
	_start_random_timer()


@rpc("any_peer", "call_remote", "reliable")
func _rpc_sync_swap(mode: bool) -> void:
	if not is_inside_tree(): return
	is_3d_mode = mode
	mode_changed.emit(is_3d_mode)
	_play_state_change_cues(is_3d_mode)
	_warned_this_cycle = false


func _play_state_change_cues(_is_3d_mode: bool) -> void:
	# The HUD turns these into a real screen flash.
	pass


# ---------------------------------------------------------------------------
# Combat API — the single source of truth for both dimensions.
# ---------------------------------------------------------------------------

## True when this player is the powerful/armed one in the CURRENT mode.
## Weapons query this before firing, so an "unarmed" player simply can't shoot.
func is_armed(player_id: int) -> bool:
	if player_id == 1:
		return is_3d_mode          # Iron Man is armed in State A (3D — AEGIS arsenal).
	return not is_3d_mode          # Blue is armed in State B (2D — AEGIS 2D kit).


func get_health(player_id: int) -> float:
	return _health.get(player_id, 0.0)


## `from_pos` = world position of the attacker/explosion (used by P2's AEGIS
## shield kit to decide guard facing and field-impact direction). `kind` is the
## weapon tag ("pulse", "beam", "melee", "bomb", ...).
func apply_damage(target_id: int, amount: float, from_pos: Vector3 = Vector3.ZERO, kind: String = "") -> void:
	if _is_over or not _health.has(target_id):
		return
	# 3D duels: the defending side (P2) carries the AEGIS shield kit. Every hit
	# is offered to it first (Aegis Field absorb / guard / parry / evade i-frames).
	if is_3d_mode and target_id == 2:
		var sh := _live_p2_kit("aegis_shield_3d")
		if sh != null and sh.has_method("receive_hit"):
			amount = float(sh.call("receive_hit", amount, from_pos, kind))
			if amount <= 0.0:
				return
		# Ant-Man size scaling: tiny Blue is evasive (42% damage), giant Blue is
		# armoured (62% damage). Normal size is unchanged (1.0).
		var an := _live_p2_kit("antman_powers_3d")
		if an != null and an.has_method("incoming_mult"):
			amount *= float(an.call("incoming_mult", kind))
	_health[target_id] = clampf(_health[target_id] - amount, 0.0, max_health)
	health_changed.emit(target_id, _health[target_id], max_health)
	damage_dealt.emit(target_id, amount)
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online:
		rpc("_rpc_sync_health", target_id, _health[target_id])
	if _health[target_id] <= 0.0:
		_end_game(target_id)


## Returns the shield / Ant-Man node owned by the CURRENT live P2 body — after a
## body-hop the abandoned shell still sits in the group but must not soak hits.
func _live_p2_kit(group_name: String) -> Node:
	for n in get_tree().get_nodes_in_group(group_name):
		if not is_instance_valid(n):
			continue
		var p = n.get("_player")
		if p == null or not is_instance_valid(p):
			continue
		if bool(p.get("is_idle_clone")) or bool(p.get("_is_dead")):
			continue
		return n
	return null


@rpc("any_peer", "call_remote", "reliable")
func _rpc_sync_health(pid: int, hp: float) -> void:
	if not is_inside_tree() or _is_over: return
	_health[pid] = hp
	health_changed.emit(pid, hp, max_health)
	if hp <= 0.0:
		_end_game(pid)


signal match_restarted

func _end_game(dead_id: int) -> void:
	_is_over = true
	timer.stop()
	_warning_timer.stop()
	var winner_id: int = 2 if dead_id == 1 else 1
	player_died.emit(dead_id)
	game_over.emit(winner_id)


func request_rematch() -> void:
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online:
		rpc("_rpc_sync_rematch")
	restart_match()


@rpc("any_peer", "call_remote", "reliable")
func _rpc_sync_rematch() -> void:
	if not is_inside_tree(): return
	restart_match()


func restart_match() -> void:
	_is_over = false
	_health[1] = max_health
	_health[2] = max_health
	is_3d_mode = true
	_warned_this_cycle = false
	health_changed.emit(1, max_health, max_health)
	health_changed.emit(2, max_health, max_health)
	mode_changed.emit(true)
	_start_random_timer()
	match_restarted.emit()


func pop_weapon_name(player_id: int, weapon_name: String) -> void:
	weapon_changed.emit(player_id, weapon_name)


# Debug: force an immediate swap. Bind the "force_swap" action in the Input Map.
func _unhandled_input(event: InputEvent) -> void:
	if _is_over:
		return
	if event.is_action_pressed("force_swap"):
		timer.stop()
		_warning_timer.stop()
		swap_dimension()


# ── Micro-profiler (used by Main.gd --bench) ─────────────────────────────────
# prof_add(key, t0) accumulates microseconds when prof_on; prof_line() renders
# the totals sorted (milliseconds) so the bench hook can print per-system cost.
var prof_on: bool = false
var prof: Dictionary = {}

func prof_add(k: String, t0: int) -> void:
	if prof_on:
		prof[k] = float(prof.get(k, 0.0)) + float(Time.get_ticks_usec() - t0)

func prof_line() -> String:
	var ks: Array = prof.keys()
	ks.sort_custom(func(a, b): return float(prof[a]) > float(prof[b]))
	var parts: Array = []
	for k in ks:
		parts.append(str(k) + "=" + str(snappedf(float(prof[k]) / 1000.0, 0.01)))
	return " ".join(parts)
