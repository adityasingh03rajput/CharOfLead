#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""Gloo wall follow-up: deterministic oldest-wall eviction (glue wall `born` stamp) +
more verbose --glue-probe cap line."""
import io, os, sys

ROOT = os.path.dirname(os.path.abspath(__file__))
S = os.path.join(ROOT, "Scripts")


def rd(p):
    with io.open(p, "r", encoding="utf-8", newline="") as f:
        return f.read()


def wr(p, s):
    with io.open(p, "w", encoding="utf-8", newline="") as f:
        f.write(s)


def sub1(t, old, new, tag):
    n = t.count(old)
    if n != 1:
        raise RuntimeError("%s: found %d" % (tag, n))
    return t.replace(old, new)


def main():
    try:
        gw_p = os.path.join(S, "GlueWall.gd")
        p3_p = os.path.join(S, "Player3D.gd")
        m_p = os.path.join(S, "Main.gd")
        gw, p3, m = rd(gw_p), rd(p3_p), rd(m_p)
        if "var born: int" not in gw:
            gw = sub1(gw, "var owner_id: int = 2\nvar life: float = LIFETIME\n",
                      "var owner_id: int = 2\nvar born: int = 0            # Time.get_ticks_msec() at spawn - Player3D evicts the oldest\nvar life: float = LIFETIME\n", "gw-born-var")
            gw = sub1(gw, "func _ready() -> void:\n\tadd_to_group(\"glue_walls_3d\")\n",
                      "func _ready() -> void:\n\tborn = Time.get_ticks_msec()\n\tadd_to_group(\"glue_walls_3d\")\n", "gw-born-set")
        if "sort_custom" not in p3:
            p3 = sub1(p3,
                      "\t\t\talive.append(g)\n\twhile alive.size() >= GLUE_MAX_WALLS:\n",
                      "\t\t\talive.append(g)\n\talive.sort_custom(func(a, b): return int(a.get(\"born\")) < int(b.get(\"born\")))\n\twhile alive.size() >= GLUE_MAX_WALLS:\n", "p3-sort")
        OLDLOG = '\t_slog("[GLUE] cap_after_4_plants alive=%d (cap 3) oldest_gone=%s" % [alive.size(), str(oldest != null and not is_instance_valid(oldest))])\n'
        NEWLOG = ('\tvar alive_info: Array = []\n'
                  '\tfor aw in alive:\n'
                  '\t\talive_info.append("%s@%s hp=%.0f born=%d" % [str(aw.name), str((aw as Node3D).global_position.snapped(Vector3.ONE * 0.1)), float(aw.get("hp")), int(aw.get("born"))])\n'
                  '\t_slog("[GLUE] cap_after_4_plants alive=%d (cap 3) oldest_gone=%s oldest_valid=%s oldest_in_group=%s" % [alive.size(), str(oldest != null and not is_instance_valid(oldest)), str(oldest != null and is_instance_valid(oldest)), str(oldest != null and is_instance_valid(oldest) and (oldest as Node).is_in_group("glue_walls_3d"))])\n'
                  '\t_slog("[GLUE] alive: %s" % " | ".join(alive_info))\n')
        if "alive_info" not in m:
            m = sub1(m, OLDLOG, NEWLOG, "probe-log")
    except Exception as e:
        print("FAIL:%s" % e)
        return 2
    wr(gw_p, gw)
    wr(p3_p, p3)
    wr(m_p, m)
    print("FIX_GLOO_OK gw=%d p3=%d main=%d" % (len(gw), len(p3), len(m)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
