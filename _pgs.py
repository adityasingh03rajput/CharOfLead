#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""Add --glue-shot (windowed screenshots of the FF-style Glue Wall: fresh / cracked / broken)."""
import io, os, sys

ROOT = os.path.dirname(os.path.abspath(__file__))
P = os.path.join(ROOT, "Scripts", "Main.gd")
with io.open(P, "r", encoding="utf-8", newline="") as f:
    s = f.read()

DISPATCH_OLD = '\tif "--glue-probe" in OS.get_cmdline_user_args() or "--glue-probe" in OS.get_cmdline_args():\n\t\t_run_glue_probe()\n'
DISPATCH_NEW = DISPATCH_OLD + '\tif "--glue-shot" in OS.get_cmdline_user_args() or "--glue-shot" in OS.get_cmdline_args():\n\t\t_run_glue_shot()\n'

FUNC_ANCHOR = '\n\n\nfunc _run_glue_probe() -> void:\n'
FUNC_NEW = '''

func _run_glue_shot() -> void:
	await get_tree().create_timer(0.3).timeout
	_start_game()
	await get_tree().create_timer(0.7).timeout
	if GameManager.timer:
		GameManager.timer.stop()
	var wt = GameManager.get("_warning_timer")
	if wt:
		wt.stop()
	var p1 = p1_3d
	var p2 = p2_3d
	var cam = env_3d.get_node_or_null("Camera3D")
	if p1 == null or p2 == null or cam == null:
		_slog("[GSHOT] FAIL")
		get_tree().quit()
		return
	for g in get_tree().get_nodes_in_group("glue_walls_3d"):
		if is_instance_valid(g):
			g.call("shatter")
	p1.global_position = Vector3(-2.2, 0.05, -11.0)
	p2.global_position = Vector3(0.0, 0.05, -4.6)
	p1.velocity = Vector3.ZERO
	p2.velocity = Vector3.ZERO
	if cam.get("target") != p2:
		cam.call("cycle_target")
	await get_tree().create_timer(0.35).timeout
	cam.set("_yaw", 0.0)
	cam.set("_pitch", -0.22)
	await get_tree().create_timer(0.3).timeout
	p2.set("_glue_cd", 0.0)
	p2.call("_plant_glue_wall_at_cursor")
	await get_tree().create_timer(0.9).timeout
	await _smoke_shot("_glueshot_1_fresh")
	var ws: Array = get_tree().get_nodes_in_group("glue_walls_3d")
	_slog("[GSHOT] walls=%d" % ws.size())
	if ws.size() > 0:
		ws[0].call("damage_wall", 118.0)
	await get_tree().create_timer(0.5).timeout
	await _smoke_shot("_glueshot_2_cracked")
	if ws.size() > 0:
		ws[0].call("damage_wall", 160.0)
	await get_tree().create_timer(0.22).timeout
	await _smoke_shot("_glueshot_3_broken")
	_slog("[GSHOT] DONE")
	get_tree().quit()
'''

if "--glue-shot" in s:
    print("ALREADY_APPLIED")
    sys.exit(0)
if s.count(DISPATCH_OLD) != 1 or s.count(FUNC_ANCHOR) != 1:
    print("FAIL counts %d %d" % (s.count(DISPATCH_OLD), s.count(FUNC_ANCHOR)))
    sys.exit(2)
s = s.replace(DISPATCH_OLD, DISPATCH_NEW).replace(FUNC_ANCHOR, FUNC_NEW + FUNC_ANCHOR)
with io.open(P, "w", encoding="utf-8", newline="") as f:
    f.write(s)
print("GLUESHOT_HOOK_OK main=%d" % len(s))
