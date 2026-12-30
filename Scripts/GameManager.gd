extends Node
## GameManager.gd (Autoload) — the single brain of Di-Wall.
## Owns the random dimension-swap timer AND the shared, cross-dimension health
## so damage dealt in either State persists through swaps. Everything else
## listens; nothing else decides.
##
## Step 2 (N-player): health/scores/round state are PID-keyed (1..32); damage is
## resolved on the authority peer only and replicated as round-state snapshots.

# --- Dimension state ---
# is_3d_mode == true  -> State A (3D Ground-Walk. Red team is powerful.)
# is_3d_mode == false -> State B (2D Wall-Walk.   Blue team is powerful.)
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
signal round_state_changed(state: String)
signal scores_changed(scores: Dictionary)

const MAX_PLAYERS := 32
const ROUND_LOBBY     := "lobby"
const ROUND_COUNTDOWN := "countdown"
const ROUND_PLAYING   := "playing"
const ROUND_ENDED     := "ended"


func spawn_bomb_networked(spawn_pos: Vector3, vel: Vector3, ang: Vector3, pid: int) -> void:
	bomb_spawned.emit(spawn_pos, vel, ang, pid)
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online:
		rpc("_rpc_sync_spawn_bomb", spawn_pos, vel, ang, pid)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_sync_spawn_bomb(spawn_pos: Vector3, vel: Vector3, ang: Vector3, pid: int) -> void:
	if not is_inside_tree(): return
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online and multiplayer.get_remote_sender_id() != 1:
		return
	if pid < 1 or pid > MAX_PLAYERS: return
	if absf(spawn_pos.x) > 20.0 or absf(spawn_pos.z) > 20.0 or spawn_pos.y < -2.0 or spawn_pos.y > 25.0:
		return
	if vel.length() > 60.0: return
	bomb_spawned.emit(spawn_pos, vel, ang, pid)

@export var min_swap_time: float = 15.0
@export var max_swap_time: float = 45.0
@export var warning_lead_time: float = 3.0
@export var max_health: float = 100.0

var is_3d_mode: bool = true
var round_state: String = ROUND_LOBBY

# Stubs consumed by MainMenu.gd; online PvP ignores ai_mode entirely.
var ai_mode:       bool = false
var ai_plays_as:   int  = 0
var ai_difficulty: int  = 1
var bot_pids: Dictionary = {}   # PID -> true for N-player bots driven on the authority

func set_bot(pid: int, enabled: bool) -> void:
	if pid <= 0 or pid > MAX_PLAYERS: return
	if enabled: bot_pids[pid] = true
	else: bot_pids.erase(pid)

func is_bot(pid: int) -> bool:
	return bot_pids.has(pid) or (ai_mode and ai_plays_as == pid)

# Chosen on the launch screen. Main.gd uses this index to build the same
# layout in both dimensions; NetworkManager forwards it to online guests.
var selected_map: int = 0
const MAP_NAMES := ["CROSSFIRE", "CITADEL", "SWITCHBACK"]


func get_map_name() -> String:
	return MAP_NAMES[clampi(selected_map, 0, MAP_NAMES.size() - 1)]

var timer: Timer
var _warning_timer: Timer
var _warned_this_cycle: bool = false

var _health: Dictionary = {1: 100.0, 2: 100.0}   # pid -> hp (1..MAX_PLAYERS)
var _scores: Dictionary = {}                      # pid -> kills
var _is_over: bool = false
var _last_winner: int = -1

# Step 2: authority-side anti-cheat validation.
const MAX_NET_DAMAGE := 60.0
const DMG_WINDOW_MSEC := 500
const DMG_MAX_PER_WINDOW := 20
const MAX_NET_WALL_DAMAGE := 200.0
var _dmg_rate: Dictionary = {}    # pid -> [window_start_msec, count]

func _check_dmg_rate(pid: int) -> bool:
	var now := Time.get_ticks_msec()
	var rec: Array = _dmg_rate.get(pid, [0, 0])
	if now - int(rec[0]) >= DMG_WINDOW_MSEC:
		rec = [now, 1]
	else:
		rec[1] = int(rec[1]) + 1
	_dmg_rate[pid] = rec
	return int(rec[1]) <= DMG_MAX_PER_WINDOW

## True only on the authority, with an envelope pid matching the sender's roster pid.
func _validate_net_actor(sender_peer: int, env: Dictionary, claimed_pid: int) -> bool:
	if claimed_pid <= 0 or claimed_pid > MAX_PLAYERS:
		return false
	var nm = get_node_or_null("/root/NetworkManager")
	if nm == null or not nm.is_server_authority():
		return false
	if int(env.get("pid", -1)) != claimed_pid:
		return false
	if nm.is_online and nm.get_pid_for_peer(sender_peer) != claimed_pid:
		return false
	return true

func _body_pos_for_pid(pid: int) -> Vector3:
	var main := get_tree().root.get_node_or_null("Main")
	if main and main.has_method("_node_for_pid_3d"):
		var b = main.call("_node_for_pid_3d", pid)
		if b and is_instance_valid(b):
			return b.global_position
	return Vector3.ZERO


func _ready() -> void:
	randomize()
	process_mode = Node.PROCESS_MODE_ALWAYS  # never freeze the swap brain

	ensure_roster()

	var nm = get_node_or_null("/root/NetworkManager")
	if nm:
		if not nm.is_registered_netbus_handler("damage"):
			nm.register_handler("damage", _on_netbus_damage)
		if not nm.is_registered_netbus_handler("round_state"):
			nm.register_handler("round_state", _on_netbus_round_state)
		if not nm.is_registered_netbus_handler("rematch"):
			nm.register_handler("rematch", _on_netbus_rematch)
		if not nm.is_registered_netbus_handler("weapon_fire"):
			nm.register_handler("weapon_fire", _on_netbus_weapon_fire)

	timer = Timer.new()
	timer.one_shot = true
	timer.timeout.connect(_on_timer_timeout)
	add_child(timer)

	_warning_timer = Timer.new()
	_warning_timer.one_shot = true
	_warning_timer.timeout.connect(_on_warning_timeout)
	add_child(_warning_timer)

	_start_random_timer()


## Make sure every pid in the roster (and the offline 1/2 pair) has health/score.
func ensure_roster() -> void:
	var pids: Dictionary = {1: true, 2: true}
	var nm = get_node_or_null("/root/NetworkManager")
	if nm:
		for entry in nm.get_roster():
			var ep := int(entry.get("pid", 0))
			if ep > 0:
				pids[ep] = true
	var changed := false
	for p in pids.keys():
		var pid := clampi(int(p), 1, MAX_PLAYERS)
		if not _health.has(pid):
			_health[pid] = max_health
			_scores[pid] = 0
			changed = true
		elif not _scores.has(pid):
			_scores[pid] = 0
	if changed and not _is_over:
		round_state_changed.emit(round_state)


func get_health_map() -> Dictionary:
	return _health.duplicate()


func get_score_map() -> Dictionary:
	return _scores.duplicate()


func get_alive_pids() -> Array:
	var out: Array = []
	for pid in _health.keys():
		if float(_health[pid]) > 0.0:
			out.append(int(pid))
	out.sort()
	return out


func get_winner_id() -> int:
	var alive := get_alive_pids()
	if alive.size() == 1:
		return alive[0]
	if alive.is_empty():
		return -1
	var best: int = alive[0]
	for pid in alive:
		if int(_scores.get(pid, 0)) > int(_scores.get(best, 0)):
			best = pid
	return best


func set_round_state(state: String, broadcast: bool = true) -> void:
	if round_state == state:
		return
	round_state = state
	round_state_changed.emit(state)
	if broadcast:
		_broadcast_round_state()


func get_round_snapshot() -> Dictionary:
	return {
		"t": "round_state",
		"state": round_state,
		"is_3d": is_3d_mode,
		"health": _health.duplicate(),
		"scores": _scores.duplicate(),
		"alive": get_alive_pids(),
		"winner": get_winner_id(),
		"over": _is_over,
	}


func _broadcast_round_state() -> void:
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online and nm.is_server_authority():
		nm.send_to_clients("round_state", get_round_snapshot())


func _on_netbus_round_state(_t: String, payload: Dictionary, _sender_peer: int, _env: Dictionary) -> void:
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_server_authority():
		return
	apply_round_snapshot(payload)


func apply_round_snapshot(snap: Dictionary) -> void:
	if snap.is_empty():
		return
	var new_state: String = str(snap.get("state", round_state))
	var hp_map: Dictionary = snap.get("health", {}) if snap.get("health", {}) is Dictionary else {}
	var sc_map: Dictionary = snap.get("scores", {}) if snap.get("scores", {}) is Dictionary else {}
	var new_mode: bool = bool(snap.get("is_3d", is_3d_mode))
	var new_over: bool = bool(snap.get("over", _is_over))
	for pid in hp_map.keys():
		var p := clampi(int(pid), 1, MAX_PLAYERS)
		var hp := clampf(float(hp_map[pid]), 0.0, max_health)
		var prev := float(_health.get(p, hp))
		_health[p] = hp
		if sc_map.has(p):
			_scores[p] = clampi(int(sc_map[p]), 0, 9999)
		if prev != hp:
			health_changed.emit(p, hp, max_health)
		if prev > 0.0 and hp <= 0.0:
			player_died.emit(p)
	if bool(snap.get("scores_changed", false)) or not sc_map.is_empty():
		scores_changed.emit(_scores.duplicate())
	if new_mode != is_3d_mode:
		is_3d_mode = new_mode
		mode_changed.emit(is_3d_mode)
	if round_state != new_state:
		round_state = new_state
		round_state_changed.emit(new_state)
	_is_over = new_over
	var winner := int(snap.get("winner", -1))
	if _is_over and winner > 0 and winner != _last_winner:
		_last_winner = winner
		game_over.emit(int(snap["winner"]))


func restart() -> void:
	_is_over = false
	ensure_roster()
	for pid in _health.keys():
		_health[pid] = max_health
		_scores[pid] = 0
	is_3d_mode = true
	timer.stop()
	_warning_timer.stop()
	set_round_state(ROUND_COUNTDOWN)
	get_tree().reload_current_scene()
	_start_random_timer()


func _start_random_timer() -> void:
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online and not nm.is_server_authority():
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
	if nm and nm.is_online and not nm.is_server_authority():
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
## Online: only the server authority triggers the swap; the result is RPC'd.
func swap_dimension() -> void:
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online and not nm.is_server_authority():
		return
	is_3d_mode = not is_3d_mode
	mode_changed.emit(is_3d_mode)
	_play_state_change_cues(is_3d_mode)
	_warned_this_cycle = false
	if nm and nm.is_online:
		rpc("_rpc_sync_swap", is_3d_mode)
		_broadcast_round_state()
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
## Odd pids = Red/Iron Man team (3D), even pids = Blue/Ant-Man team (2D).
## 1 and 2 keep the exact original 2-player behaviour.
func is_armed(player_id: int) -> bool:
	if player_id <= 0:
		return false
	if player_id % 2 == 1:
		return is_3d_mode          # Red/Iron Man is armed in State A (3D).
	return not is_3d_mode          # Blue/Ant-Man is armed in State B (2D).


func get_health(player_id: int) -> float:
	return float(_health.get(player_id, 0.0))


func get_score(player_id: int) -> int:
	return int(_scores.get(player_id, 0))


## Authority-only damage entry point. Clients forward their intent to the
## authority over NetBus and never mutate local health.
## `source_pid` identifies the attacker for kill scoring; `weapon` is the tag
## ("pulse", "beam", "melee", "bomb", ...). Legacy callers that passed
## `(target, amount, from_pos, kind)` are still accepted.
func apply_damage(target_pid: int, amount: float, source_pid: Variant = -1, weapon: String = "", from_pos: Vector3 = Vector3.ZERO) -> void:
	var src_pid: int = -1
	var origin: Vector3 = from_pos
	var wpn: String = weapon
	if source_pid is Vector3:
		origin = source_pid
	elif source_pid is int:
		src_pid = int(source_pid)
	target_pid = clampi(target_pid, 1, MAX_PLAYERS)
	ensure_roster()

	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online and not nm.is_server_authority():
		nm.send_to_authority("damage", {
			"target": target_pid, "amount": amount,
			"source": src_pid, "weapon": wpn, "from": origin,
		})
		return
	_apply_damage_authoritative(target_pid, amount, src_pid, wpn, origin)


func _on_netbus_damage(_t: String, payload: Dictionary, sender_peer: int, env: Dictionary) -> void:
	var src := int(payload.get("source", -1))
	if not _validate_net_actor(sender_peer, env, src):
		return
	var target_pid := int(payload.get("target", 0))
	var amount := float(payload.get("amount", 0.0))
	if target_pid < 1 or target_pid > MAX_PLAYERS or target_pid == src or not _health.has(target_pid):
		return
	if (target_pid % 2) == (src % 2):
		return
	if amount <= 0.0 or amount > MAX_NET_DAMAGE or not _check_dmg_rate(src):
		return
	var from_pos = payload.get("from", Vector3.ZERO)
	if not (from_pos is Vector3):
		from_pos = Vector3.ZERO
	if (from_pos as Vector3).distance_to(_body_pos_for_pid(src)) > 60.0:
		return
	_apply_damage_authoritative(target_pid, amount, src, str(payload.get("weapon", "")), from_pos)


func _apply_damage_authoritative(target_pid: int, amount: float, source_pid: int, weapon: String, from_pos: Vector3) -> void:
	if _is_over or round_state == ROUND_ENDED or not _health.has(target_pid):
		return
	# 3D duels: the defending side carries the AEGIS shield kit. Every hit
	# is offered to it first (Aegis Field absorb / guard / parry / evade i-frames).
	if is_3d_mode and not is_armed(target_pid):
		var sh := _live_kit_for_pid(target_pid, "aegis_shield_3d")
		if sh != null and sh.has_method("receive_hit"):
			amount = float(sh.call("receive_hit", amount, from_pos, weapon))
			if amount <= 0.0:
				return
		# Ant-Man size scaling: tiny is evasive (42% damage), giant is
		# armoured (62% damage). Normal size is unchanged (1.0).
		var an := _live_kit_for_pid(target_pid, "antman_powers_3d")
		if an != null and an.has_method("incoming_mult"):
			amount *= float(an.call("incoming_mult", weapon))
	_health[target_pid] = clampf(float(_health[target_pid]) - amount, 0.0, max_health)
	health_changed.emit(target_pid, _health[target_pid], max_health)
	damage_dealt.emit(target_pid, amount)
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online:
		rpc("_rpc_sync_health", target_pid, _health[target_pid])
		_broadcast_round_state()
	if float(_health[target_pid]) <= 0.0:
		if source_pid > 0 and source_pid != target_pid and _scores.has(source_pid):
			_scores[source_pid] = int(_scores[source_pid]) + 1
			scores_changed.emit(_scores.duplicate())
		_end_game(target_pid)


## Returns the shield / Ant-Man node owned by a specific live player body —
## after a body-hop the abandoned shell still sits in the group but must not
## soak hits. Kept `_live_p2_kit` as a compatibility wrapper.
func _live_kit_for_pid(pid: int, group_name: String) -> Node:
	for n in get_tree().get_nodes_in_group(group_name):
		if not is_instance_valid(n):
			continue
		var p = n.get("_player")
		if p == null or not is_instance_valid(p):
			continue
		if int(p.get("player_id")) != pid:
			continue
		if p.get("is_idle_clone") == true or p.get("_is_dead") == true:
			continue
		return n
	return null


func _live_p2_kit(group_name: String) -> Node:
	return _live_kit_for_pid(2, group_name)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_sync_health(pid: int, hp: float) -> void:
	if not is_inside_tree() or _is_over: return
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online and multiplayer.get_remote_sender_id() != 1:
		return
	if pid < 1 or pid > MAX_PLAYERS: return
	var clamped := clampf(float(hp), 0.0, max_health)
	_health[pid] = clamped
	health_changed.emit(pid, clamped, max_health)
	if clamped <= 0.0:
		_end_game(pid)


signal match_restarted

func _end_game(dead_id: int) -> void:
	if _is_over:
		return
	_is_over = true
	_last_winner = -1
	set_round_state(ROUND_ENDED)
	timer.stop()
	_warning_timer.stop()
	var winner_id: int = get_winner_id()
	if winner_id <= 0:
		winner_id = 2 if dead_id == 1 else 1
	player_died.emit(dead_id)
	game_over.emit(winner_id)
	_broadcast_round_state()


func request_rematch() -> void:
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online:
		nm.send_to_authority("rematch", {})
	restart_match()


func _on_netbus_rematch(_t: String, _payload: Dictionary, _sender_peer: int, _env: Dictionary) -> void:
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_server_authority():
		rpc("_rpc_sync_rematch")


## Weapon / bomb damage entry point: clients send a single "weapon_fire" intent
## (optionally including a Gloo Wall hit) to the authority; only the authority
## calls apply_damage() and GlueWall.damage_wall() and replicates the results.
func combat_hit(source_pid: int, target_pid: int, amount: float, weapon: String = "",
		origin: Vector3 = Vector3.ZERO, wall_id: int = 0, wall_dmg: float = 0.0) -> void:
	var nm = get_node_or_null("/root/NetworkManager")
	if nm and nm.is_online and not nm.is_server_authority():
		nm.send_to_authority("weapon_fire", {
			"source": source_pid, "target": target_pid, "amount": amount,
			"weapon": weapon, "origin": origin,
			"wall_id": wall_id, "wall_dmg": wall_dmg,
		})
		return
	if target_pid > 0 and amount > 0.0:
		apply_damage(target_pid, amount, source_pid, weapon, origin)
	if wall_id > 0 and wall_dmg > 0.0:
		var main := get_tree().root.get_node_or_null("Main")
		if main and main.has_method("_authority_damage_wall"):
			main.call("_authority_damage_wall", wall_id, wall_dmg)


func _on_netbus_weapon_fire(_t: String, payload: Dictionary, sender_peer: int, env: Dictionary) -> void:
	var src := int(payload.get("source", -1))
	if not _validate_net_actor(sender_peer, env, src):
		return
	var target := int(payload.get("target", 0))
	var amount := float(payload.get("amount", 0.0))
	var wall_dmg := float(payload.get("wall_dmg", 0.0))
	if target > 0 and (target < 1 or target > MAX_PLAYERS or target == src or (target % 2) == (src % 2)):
		return
	if amount < 0.0 or amount > MAX_NET_DAMAGE or wall_dmg < 0.0 or wall_dmg > MAX_NET_WALL_DAMAGE:
		return
	if (amount > 0.0 or wall_dmg > 0.0) and not _check_dmg_rate(src):
		return
	var origin = payload.get("origin", Vector3.ZERO)
	if not (origin is Vector3):
		origin = Vector3.ZERO
	if (origin as Vector3).distance_to(_body_pos_for_pid(src)) > 60.0:
		return
	combat_hit(src, target, amount, str(payload.get("weapon", "")), origin, int(payload.get("wall_id", 0)), wall_dmg)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_sync_rematch() -> void:
	if not is_inside_tree(): return
	restart_match()


func restart_match() -> void:
	ensure_roster()
	_is_over = false
	_last_winner = -1
	for pid in _health.keys():
		_health[pid] = max_health
		_scores[pid] = 0
		health_changed.emit(pid, max_health, max_health)
	scores_changed.emit(_scores.duplicate())
	is_3d_mode = true
	_warned_this_cycle = false
	set_round_state(ROUND_PLAYING)
	_broadcast_round_state()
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
