#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""--glue-probe: capture oldest_was_valid before eviction (Godot 4: a freed object == null,
so the old expression could not tell 'evicted' from 'never existed')."""
import io, os, sys

ROOT = os.path.dirname(os.path.abspath(__file__))
P = os.path.join(ROOT, "Scripts", "Main.gd")
with io.open(P, "r", encoding="utf-8", newline="") as f:
    s = f.read()
OLD1 = '\tvar oldest = w2[0] if w2.size() > 0 else null\n'
NEW1 = '\tvar oldest = w2[0] if w2.size() > 0 else null\n\tvar oldest_was_valid: bool = oldest != null and is_instance_valid(oldest)\n'
OLD2 = '\t_slog("[GLUE] cap_after_4_plants alive=%d (cap 3) oldest_gone=%s oldest_valid=%s oldest_in_group=%s" % [alive.size(), str(oldest != null and not is_instance_valid(oldest)), str(oldest != null and is_instance_valid(oldest)), str(oldest != null and is_instance_valid(oldest) and (oldest as Node).is_in_group("glue_walls_3d"))])\n'
NEW2 = '\t_slog("[GLUE] cap_after_4_plants alive=%d (cap 3) oldest_gone=%s (was_live=%s)" % [alive.size(), str(oldest_was_valid and not is_instance_valid(oldest)), str(oldest_was_valid)])\n'
if "oldest_was_valid" in s:
    print("ALREADY_APPLIED")
    sys.exit(0)
if s.count(OLD1) != 1 or s.count(OLD2) != 1:
    print("FAIL counts %d %d" % (s.count(OLD1), s.count(OLD2)))
    sys.exit(2)
s = s.replace(OLD1, NEW1).replace(OLD2, NEW2)
with io.open(P, "w", encoding="utf-8", newline="") as f:
    f.write(s)
print("PROBE_LOG_OK main=%d" % len(s))
