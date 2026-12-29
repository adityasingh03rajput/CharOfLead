#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""Free Fire-style Gloo Wall for CoL (Blue's Glue Wall) — code side.
GlueWall.gd itself is replaced by curl (scratch/pc/GlueWall_new.gd).  This patcher
edits the 5 files that hook it up:
  Player3D.gd      : FF placement (3.2 m in FRONT along the camera look dir), cap 3
                     walls with oldest-shatters eviction, 1 s throw delay.
  WeaponFactory.gd : hits on the wall chip its durability (_try_damage), fat beams are
                     clamped at the wall, area attacks chew walls in radius.
  Bomb.gd          : grenade blast damages walls.
  AIController.gd  : AI Blue throws the FF wall every 5 s.
  Main.gd          : F5 help text + rewritten --glue-probe regression.
Idempotent; prints PATCH_GLOO_OK / ALREADY_APPLIED / FAIL:<why>.
"""
import io, os, sys, shutil

ROOT = os.path.dirname(os.path.abspath(__file__))
SCRIPTS = os.path.join(ROOT, "Scripts")
BAK = os.path.join(SCRIPTS, "_pre_glue_ff_backup")


def rd(p):
    with io.open(p, "r", encoding="utf-8", newline="") as f:
        return f.read()


def wr(p, s):
    with io.open(p, "w", encoding="utf-8", newline="") as f:
        f.write(s)


def backup(name):
    if not os.path.isdir(BAK):
        os.makedirs(BAK)
    dst = os.path.join(BAK, "Scripts__" + name)
    if not os.path.exists(dst):
        shutil.copyfile(os.path.join(SCRIPTS, name), dst)


def sub1(text, old, new, tag):
    n = text.count(old)
    if n != 1:
        raise RuntimeError("%s: snippet found %d times (need 1)" % (tag, n))
    return text.replace(old, new)


# ── Player3D.gd ──────────────────────────────────────────────────────────────
P3D_CONST_OLD = 'const GLUE_COOLDOWN   := 6.0\nconst GLUE_MAX_WALLS  := 2\n'
P3D_CONST_NEW = ('const GLUE_COOLDOWN   := 1.0   # Free Fire-style: short throw delay - the 3-wall cap is the real limit\n'
                 'const GLUE_MAX_WALLS  := 3\n'
                 'const GLUE_PLACE_DIST := 3.2   # the wall pops up this far in FRONT of Blue, facing his view\n')

P3D_CAP_OLD = '\tif get_tree().get_nodes_in_group("glue_walls_3d").size() >= GLUE_MAX_WALLS:\n\t\treturn\n'
P3D_CAP_NEW = ('\t# Free Fire rule: max 3 walls alive - planting a 4th shatters the OLDEST one.\n'
               '\tvar alive: Array = []\n'
               '\tfor g in get_tree().get_nodes_in_group("glue_walls_3d"):\n'
               '\t\tif is_instance_valid(g) and g.get("_ending") != true:\n'
               '\t\t\talive.append(g)\n'
               '\twhile alive.size() >= GLUE_MAX_WALLS:\n'
               '\t\tvar oldest = alive.pop_front()\n'
               '\t\tif is_instance_valid(oldest) and oldest.has_method("shatter"):\n'
               '\t\t\toldest.call("shatter")\n'
               '\t\telif is_instance_valid(oldest):\n'
               '\t\t\toldest.queue_free()\n')

P3D_CURSOR_OLD = (
    '## Human Blue (F5): plant the wall at the crosshair point (camera centre).\n'
    'func _plant_glue_wall_at_cursor() -> void:\n'
    '\tvar cam := get_viewport().get_camera_3d()\n'
    '\tvar gp: Vector3 = global_position - global_transform.basis.z * 3.0\n'
    '\tif cam != null:\n'
    '\t\tvar sc: Vector2 = get_viewport().get_visible_rect().size / 2.0\n'
    '\t\tvar from: Vector3 = cam.project_ray_origin(sc)\n'
    '\t\tvar rn: Vector3 = cam.project_ray_normal(sc)\n'
    '\t\tvar q := PhysicsRayQueryParameters3D.create(from, from + rn * 60.0)\n'
    '\t\tq.collision_mask = 1\n'
    '\t\tq.exclude = [get_rid()]\n'
    '\t\tvar hit := get_world_3d().direct_space_state.intersect_ray(q)\n'
    '\t\tgp = hit.get("position") if not hit.is_empty() else from + rn * 6.0\n'
    '\tvar back: Vector3 = gp - global_position\n'
    '\tback.y = 0.0\n'
    '\tif back.length_squared() > 0.04:\n'
    '\t\tgp -= back.normalized() * 0.6\n'
    '\tplant_glue_wall_at(gp)\n'
)
P3D_CURSOR_NEW = (
    '## Human Blue (F5): Free Fire-style Gloo Wall - the wall pops up GLUE_PLACE_DIST in\n'
    '## FRONT of Blue, facing the way the camera looks (turn to the threat first; there is\n'
    '## no crosshair sniping any more).\n'
    'func _plant_glue_wall_at_cursor() -> void:\n'
    '\tvar dir := Vector3.ZERO\n'
    '\tvar cam := get_viewport().get_camera_3d()\n'
    '\tif cam != null:\n'
    '\t\tvar cf: Vector3 = -cam.global_transform.basis.z\n'
    '\t\tdir = Vector3(cf.x, 0.0, cf.z)\n'
    '\tif dir.length_squared() < 0.0001:\n'
    '\t\tdir = -global_transform.basis.z\n'
    '\t\tdir.y = 0.0\n'
    '\tif dir.length_squared() < 0.0001:\n'
    '\t\tdir = Vector3.FORWARD\n'
    '\tdir = dir.normalized()\n'
    '\tvar dist: float = GLUE_PLACE_DIST\n'
    '\t# Never punch the wall through solid level geometry: shorten if something is in the way.\n'
    '\tvar chest: Vector3 = global_position + Vector3.UP * 1.0\n'
    '\tvar q := PhysicsRayQueryParameters3D.create(chest, chest + dir * (GLUE_PLACE_DIST + 0.4), 1, [get_rid()])\n'
    '\tvar hit := get_world_3d().direct_space_state.intersect_ray(q)\n'
    '\tif not hit.is_empty():\n'
    '\t\tvar hitp: Vector3 = hit.get("position", chest)\n'
    '\t\tdist = maxf(1.4, Vector2(hitp.x - global_position.x, hitp.z - global_position.z).length() - 0.45)\n'
    '\tplant_glue_wall_at(global_position + dir * dist)\n'
)

# ── WeaponFactory.gd ─────────────────────────────────────────────────────────
WF_CONST_OLD = 'const CYAN := Color(0.50, 0.93, 1.0)\n'
WF_CONST_NEW = 'const WALL_DMG_SCALE := 0.75                     # weapon damage -> Glue Wall durability\nconst CYAN := Color(0.50, 0.93, 1.0)\n'

WF_HELPERS_ANCHOR = 'func _ray(from: Vector3, to: Vector3) -> Dictionary:\n'
WF_HELPERS = (
    '## ── Glue Wall cover (Blue\'s Free Fire-style Gloo Wall) ──────────────────────\n'
    'func _self_pid() -> int:\n'
    '\tvar pid = _player.get("player_id") if _player != null else null\n'
    '\treturn int(pid) if pid != null else 1\n'
    '\n'
    '\n'
    'func _glue_wall_of(col) -> Node:\n'
    '\tif col == null or not (col is Node):\n'
    '\t\treturn null\n'
    '\tvar n := col as Node\n'
    '\tif n.is_in_group("glue_walls_3d"):\n'
    '\t\treturn n\n'
    '\tvar p := n.get_parent()\n'
    '\tif p != null and p is Node and (p as Node).is_in_group("glue_walls_3d"):\n'
    '\t\treturn p\n'
    '\treturn null\n'
    '\n'
    '\n'
    '## Ray test against cover: returns the Glue Wall the segment a->b runs into ({} if none).\n'
    'func _glue_wall_on_segment(a: Vector3, b: Vector3) -> Dictionary:\n'
    '\tif _player == null or not _player.is_inside_tree():\n'
    '\t\treturn {}\n'
    '\tvar space := _player.get_world_3d().direct_space_state\n'
    '\tvar q := PhysicsRayQueryParameters3D.create(a, b)\n'
    '\tq.collision_mask = 1\n'
    '\tq.exclude = [_player.get_rid()]\n'
    '\tvar r := space.intersect_ray(q)\n'
    '\tif r.is_empty():\n'
    '\t\treturn {}\n'
    '\tif _glue_wall_of(r.get("collider")) == null:\n'
    '\t\treturn {}\n'
    '\treturn r\n'
    '\n'
    '\n'
    '## Area attacks chew through enemy-side walls inside their blast.\n'
    'func _damage_walls_near_segment(a: Vector3, b: Vector3, radius: float, dmg: float) -> void:\n'
    '\tif _player == null or not _player.is_inside_tree():\n'
    '\t\treturn\n'
    '\tfor w in _player.get_tree().get_nodes_in_group("glue_walls_3d"):\n'
    '\t\tif not is_instance_valid(w) or w.get("_ending") == true:\n'
    '\t\t\tcontinue\n'
    '\t\tif int(w.get("owner_id")) == _self_pid():\n'
    '\t\t\tcontinue\n'
    '\t\tvar c: Vector3 = (w as Node3D).global_position + Vector3(0.0, 1.2, 0.0)\n'
    '\t\tvar cp: Vector3 = Geometry3D.get_closest_point_to_segment(c, a, b)\n'
    '\t\tif cp.distance_to(c) <= radius + 1.4:\n'
    '\t\t\tw.call("damage_wall", dmg * WALL_DMG_SCALE * 0.6)\n'
    '\n'
    '\n'
)

WF_TRY_OLD = ('\t\tif GameManager:\n'
              '\t\t\tvar hp: Vector3 = hit.get("position", Vector3.ZERO)\n'
              '\t\t\tGameManager.apply_damage(_target_id(), dmg, _player.global_position, kind)\n'
              '\t\t\tspawn_blood(hp, hit.get("normal", Vector3.UP))\n'
              '\t\treturn true\n'
              '\treturn false\n')
WF_TRY_NEW = ('\t\tif GameManager:\n'
              '\t\t\tvar hp: Vector3 = hit.get("position", Vector3.ZERO)\n'
              '\t\t\tGameManager.apply_damage(_target_id(), dmg, _player.global_position, kind)\n'
              '\t\t\tspawn_blood(hp, hit.get("normal", Vector3.UP))\n'
              '\t\treturn true\n'
              '\t# Glue Wall cover: the shot chips the wall\'s durability instead of passing through\n'
              '\t# (the owner\'s own wall only blocks - Free Fire: your wall blocks your shots too).\n'
              '\tvar gw := _glue_wall_of(col)\n'
              '\tif gw != null:\n'
              '\t\tif int(gw.get("owner_id")) != _self_pid():\n'
              '\t\t\tgw.call("damage_wall", dmg * WALL_DMG_SCALE)\n'
              '\t\tspawn_spark(hit.get("position", Vector3.ZERO), hit.get("normal", Vector3.UP))\n'
              '\t\treturn true\n'
              '\treturn false\n')

WF_RPD_OLD = ('func _ray_proximity_damage(a: Vector3, b: Vector3, radius: float, dmg: float, kind: String) -> bool:\n'
              '\tfor e in _enemies():\n')
WF_RPD_NEW = ('func _ray_proximity_damage(a: Vector3, b: Vector3, radius: float, dmg: float, kind: String) -> bool:\n'
              '\t# Glue Wall cover stops fat beams too: cut the beam at the first wall it meets so\n'
              '\t# nothing behind it is hit, and chip every enemy wall inside the blast radius.\n'
              '\tvar wh := _glue_wall_on_segment(a, b)\n'
              '\tif not wh.is_empty():\n'
              '\t\tb = wh.get("position", b)\n'
              '\t_damage_walls_near_segment(a, b, radius, dmg)\n'
              '\tfor e in _enemies():\n')

WF_PS_OLD = ('func _proximity_sphere(center: Vector3, radius: float, dmg: float, kind: String) -> bool:\n'
             '\tfor e in _enemies():\n')
WF_PS_NEW = ('func _proximity_sphere(center: Vector3, radius: float, dmg: float, kind: String) -> bool:\n'
             '\t_damage_walls_near_segment(center, center, radius, dmg)\n'
             '\tfor e in _enemies():\n')

# ── Bomb.gd ──────────────────────────────────────────────────────────────────
BOMB_ANCHOR = ('\tvar bx := clampf(global_position.x * 32.0, -420.0, 420.0)\n'
               '\tvar by := clampf(global_position.z * 32.0, -300.0, 300.0)\n'
               '\tvar b2d := Vector2(bx, by)\n')
BOMB_NEW = ('\t# Grenade blast blows Glue Walls apart (Free Fire: frags damage Gloo Walls).\n'
            '\tfor gw in get_tree().get_nodes_in_group("glue_walls_3d"):\n'
            '\t\tif is_instance_valid(gw) and gw.has_method("damage_wall"):\n'
            '\t\t\tvar wd: float = global_position.distance_to((gw as Node3D).global_position + Vector3(0.0, 1.2, 0.0))\n'
            '\t\t\tif wd <= 6.5:\n'
            '\t\t\t\tgw.call("damage_wall", lerpf(150.0, 50.0, clampf(wd / 6.5, 0.0, 1.0)))\n'
            '\tvar bx := clampf(global_position.x * 32.0, -420.0, 420.0)\n'
            '\tvar by := clampf(global_position.z * 32.0, -300.0, 300.0)\n'
            '\tvar b2d := Vector2(bx, by)\n')

# ── AIController.gd ──────────────────────────────────────────────────────────
AI_OLD = '\t_glue_cd = 7.0\n'
AI_NEW = '\t_glue_cd = 5.0\n'

# ── Main.gd ──────────────────────────────────────────────────────────────────
HELP_OLD = '\t_add_help_line(content, "F5 (3D)", "GLUE WALL - sticky Pym barrier at the crosshair: blocks Iron Man\'s shots, slows anything that touches it (6 s recharge, max 2)")\n'
HELP_NEW = ('\t_add_help_line(content, "F5 (3D)", "GLUE WALL - Free Fire-style cover: a wall pops up 3 m in front of Blue, facing where he looks. 200 HP - it cracks as Iron Man shoots it, breaks when depleted, or melts after 22 s. Blocks bullets and movement for both sides, and slows anyone who touches the gel. Max 3 walls - a 4th shatters the oldest")\n')

PROBE_START = 'func _run_glue_probe() -> void:\n'
PROBE_END_MARK = '\n\n\n## --clone-probe:'

PROBE_NEW = '''func _run_glue_probe() -> void:
	await get_tree().create_timer(0.2).timeout
	_start_game()
	await get_tree().create_timer(0.45).timeout
	if GameManager.timer:
		GameManager.timer.stop()
	var wt = GameManager.get("_warning_timer")
	if wt:
		wt.stop()
	var p1 = p1_3d
	var p2 = p2_3d
	if p1 == null or p2 == null:
		_slog("[GLUE] FAIL no 3d bodies")
		get_tree().quit()
		return
	var ctrl = p2.get("ai_controller")
	if ctrl:
		ctrl.set_process(false)
		ctrl.set_physics_process(false)
	var cam = env_3d.get_node_or_null("Camera3D")
	for g in get_tree().get_nodes_in_group("glue_walls_3d"):
		if is_instance_valid(g):
			g.call("shatter")
	await get_tree().create_timer(0.35).timeout
	# ── 1) F5 placement: the wall pops up in FRONT of Blue along the camera's look dir ──
	p1.global_position = Vector3(0.0, 0.05, -11.0)
	p2.global_position = Vector3(0.0, 0.05, -5.5)
	p1.velocity = Vector3.ZERO
	p2.velocity = Vector3.ZERO
	if cam and cam.get("target") != p2:
		cam.call("cycle_target")
	await get_tree().create_timer(0.3).timeout
	if cam:
		cam.set("_yaw", 0.0)
		cam.set("_pitch", -0.12)
	await get_tree().create_timer(0.2).timeout
	var want: Vector3 = p2.global_position + Vector3(0.0, 0.0, -3.2)
	if cam:
		var cf: Vector3 = -cam.global_transform.basis.z
		var fd := Vector3(cf.x, 0.0, cf.z)
		if fd.length_squared() > 0.0001:
			want = p2.global_position + fd.normalized() * 3.2
	p2.set("_glue_cd", 0.0)
	p2.call("_plant_glue_wall_at_cursor")
	await get_tree().create_timer(0.35).timeout
	var walls: Array = get_tree().get_nodes_in_group("glue_walls_3d")
	if walls.is_empty():
		_slog("[GLUE] front_place walls=0 -> FAIL")
		_slog("[GLUE] DONE fail")
		get_tree().quit()
		return
	var wall = walls[0]
	_slog("[GLUE] front_place walls=%d p2=%s wall=%s want=%s err=%.2f" % [walls.size(), str(p2.global_position.snapped(Vector3.ONE * 0.01)), str((wall as Node3D).global_position.snapped(Vector3.ONE * 0.01)), str(want.snapped(Vector3.ONE * 0.01)), (wall as Node3D).global_position.distance_to(want)])
	_slog("[GLUE] wall hp=%.0f life=%.1f" % [float(wall.get("hp")), float(wall.get("life"))])
	# ── 2) cover blocks Iron Man's ray; shooting the wall chips durability, never Blue ──
	var wpn = p1.get("_weapon")
	var from: Vector3 = p1.global_position + Vector3(0.0, 1.2, 0.0)
	var to: Vector3 = p2.global_position + Vector3(0.0, 1.0, 0.0)
	var res: Dictionary = wpn.call("_ray", from, to)
	var col = res.get("collider")
	_slog("[GLUE] ray_blocked=%s is_wall_body=%s" % [str(not res.is_empty()), str(col == wall.get("body"))])
	var hp0: float = float(wall.get("hp"))
	var blue0: float = float(GameManager.get_health(2))
	var hit_ok: bool = bool(wpn.call("_try_damage", res, 80.0, "pulse"))
	var hp1: float = float(wall.get("hp"))
	var blue1: float = float(GameManager.get_health(2))
	_slog("[GLUE] shot_on_wall landed=%s hp %.0f->%.0f (expect -60) blue_hp %.0f->%.0f (must not change)" % [str(hit_ok), hp0, hp1, blue0, blue1])
	var st_after_shot: int = int(wall.get("_crack_stage"))
	wall.call("damage_wall", 70.0)
	var st2: int = int(wall.get("_crack_stage"))
	wall.call("damage_wall", 60.0)
	var st3: int = int(wall.get("_crack_stage"))
	var crk: Array = wall.get("_cracks")
	var shown: int = 0
	for c in crk:
		if c is Node3D and (c as Node3D).visible:
			shown += 1
	_slog("[GLUE] cracks stages %d -> %d -> %d (hp=%.0f) crack_lines_visible=%d" % [st_after_shot, st2, st3, float(wall.get("hp")), shown])
	# ── 3) durability gone -> shatters, shots pass through again ──
	wall.call("damage_wall", 50.0)
	await get_tree().create_timer(0.45).timeout
	var res2: Dictionary = wpn.call("_ray", from, to)
	var col2 = res2.get("collider")
	_slog("[GLUE] broken=%s walls=%d ray_free=%s col2=%s" % [str(not is_instance_valid(wall)), get_tree().get_nodes_in_group("glue_walls_3d").size(), str(col2 == p2), str(col2)])
	# ── 4) glue twist: an enemy touching the gel is slowed ──
	p2.set("_glue_cd", 0.0)
	p2.call("plant_glue_wall_at", Vector3(0.0, 0.0, -8.2))
	await get_tree().create_timer(0.3).timeout
	var w2: Array = get_tree().get_nodes_in_group("glue_walls_3d")
	var oldest = w2[0] if w2.size() > 0 else null
	p1.global_position = Vector3(0.0, 0.05, -8.2)
	p1.velocity = Vector3.ZERO
	await get_tree().create_timer(0.25).timeout
	_slog("[GLUE] glued_p1 glue_t=%.2f" % float(p1.get("glue_t")))
	p1.global_position = P1_3D_SPAWN
	await get_tree().create_timer(0.1).timeout
	# ── 5) Free Fire cap: 3 walls alive, the 4th shatters the oldest ──
	for i in 3:
		p2.set("_glue_cd", 0.0)
		p2.call("plant_glue_wall_at", Vector3(-2.0 + float(i) * 2.0, 0.0, -8.2))
		await get_tree().create_timer(0.08).timeout
	await get_tree().create_timer(0.45).timeout
	var alive: Array = get_tree().get_nodes_in_group("glue_walls_3d")
	_slog("[GLUE] cap_after_4_plants alive=%d (cap 3) oldest_gone=%s" % [alive.size(), str(oldest != null and not is_instance_valid(oldest))])
	# ── 6) natural melt ──
	var melting = alive[0] if alive.size() > 0 else null
	if melting != null:
		melting.set("life", 0.35)
	await get_tree().create_timer(1.0).timeout
	_slog("[GLUE] expired=%s" % str(melting == null or not is_instance_valid(melting)))
	_slog("[GLUE] DONE")
	get_tree().quit()
'''


def main():
    p3d_p = os.path.join(SCRIPTS, "Player3D.gd")
    wf_p = os.path.join(SCRIPTS, "WeaponFactory.gd")
    bomb_p = os.path.join(SCRIPTS, "Bomb.gd")
    ai_p = os.path.join(SCRIPTS, "AIController.gd")
    main_p = os.path.join(SCRIPTS, "Main.gd")
    gw_p = os.path.join(SCRIPTS, "GlueWall.gd")

    p3d, wf, bomb, ai, main_s = rd(p3d_p), rd(wf_p), rd(bomb_p), rd(ai_p), rd(main_p)
    gw = rd(gw_p)

    if "GLUE_PLACE_DIST" in p3d and "_glue_wall_of" in wf and "glue_walls_3d" in bomb and "front_place" in main_s and "MAX_HP" in gw:
        print("ALREADY_APPLIED")
        return 0
    try:
        # GlueWall.gd must already be the new file (curl step) - verify.
        if "func damage_wall" not in gw or "MAX_HP" not in gw:
            raise RuntimeError("GlueWall.gd is not the new Free Fire version (curl step missing)")
        if "GLUE_PLACE_DIST" not in p3d:
            p3d = sub1(p3d, P3D_CONST_OLD, P3D_CONST_NEW, "p3d-consts")
            p3d = sub1(p3d, P3D_CAP_OLD, P3D_CAP_NEW, "p3d-cap")
            p3d = sub1(p3d, P3D_CURSOR_OLD, P3D_CURSOR_NEW, "p3d-cursor")
        if "_glue_wall_of" not in wf:
            wf = sub1(wf, WF_CONST_OLD, WF_CONST_NEW, "wf-const")
            wf = sub1(wf, WF_HELPERS_ANCHOR, WF_HELPERS + WF_HELPERS_ANCHOR, "wf-helpers")
            wf = sub1(wf, WF_TRY_OLD, WF_TRY_NEW, "wf-try")
            wf = sub1(wf, WF_RPD_OLD, WF_RPD_NEW, "wf-rpd")
            wf = sub1(wf, WF_PS_OLD, WF_PS_NEW, "wf-ps")
        if "glue_walls_3d" not in bomb:
            bomb = sub1(bomb, BOMB_ANCHOR, BOMB_NEW, "bomb")
        if AI_OLD in ai:
            ai = sub1(ai, AI_OLD, AI_NEW, "ai-cd")
        if "GLUE WALL - Free Fire-style" not in main_s:
            main_s = sub1(main_s, HELP_OLD, HELP_NEW, "help")
        if "front_place" not in main_s:
            i0 = main_s.find(PROBE_START)
            if i0 < 0:
                raise RuntimeError("glue-probe start not found")
            i1 = main_s.find(PROBE_END_MARK, i0)
            if i1 < 0:
                raise RuntimeError("glue-probe end marker not found")
            main_s = main_s[:i0] + PROBE_NEW.rstrip("\n") + main_s[i1:]
    except Exception as e:
        print("FAIL:%s" % e)
        return 2

    backup("GlueWall.gd")
    backup("Player3D.gd")
    backup("WeaponFactory.gd")
    backup("Bomb.gd")
    backup("AIController.gd")
    backup("Main.gd")
    wr(p3d_p, p3d)
    wr(wf_p, wf)
    wr(bomb_p, bomb)
    wr(ai_p, ai)
    wr(main_p, main_s)
    print("PATCH_GLOO_OK p3d=%d wf=%d bomb=%d ai=%d main=%d gw=%d" % (len(p3d), len(wf), len(bomb), len(ai), len(main_s), len(gw)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
