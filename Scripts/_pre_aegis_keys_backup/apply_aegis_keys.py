"""apply_aegis_keys.py — CoL controls -> AEGIS layout (+ two-player conflict fixes).
Run from the CharOfLead project root:  py apply_aegis_keys.py
Originals are kept in Scripts/_pre_aegis_keys_backup and every re-run rebuilds from them (idempotent)."""
import io, os, re, sys, shutil, json

ROOT = os.path.dirname(os.path.abspath(__file__))
SPEC = json.load(io.open(os.path.join(ROOT, "aegis_keys_edits.json"), encoding="utf-8"))
BK = os.path.join(ROOT, "Scripts", "_pre_aegis_keys_backup")
FILES = sorted(set([s["file"] for s in SPEC["subs"]] + [b["file"] for b in SPEC["blocks"]] + ["project.godot"]))
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8")

os.makedirs(BK, exist_ok=True)
def bkpath(f):
    return os.path.join(BK, f.replace("/", "__"))
for f in FILES:
    if not os.path.exists(bkpath(f)):
        shutil.copyfile(os.path.join(ROOT, f), bkpath(f))

texts = {}
for f in FILES:
    texts[f] = io.open(bkpath(f), encoding="utf-8", newline="").read()

fails = []
# ---- single-substring edits
for s in SPEC["subs"]:
    t = texts[s["file"]]
    n = t.count(s["old"])
    if n != 1:
        fails.append("%s x%d" % (s["label"], n))
        continue
    texts[s["file"]] = t.replace(s["old"], s["new"])
    print("sub  OK  " + s["label"])

# ---- whole-line block edits (indentation preserved from the first matched line)
for b in SPEC["blocks"]:
    t = texts[b["file"]]
    lines = t.split("\n")
    si = [i for i, l in enumerate(lines) if b["start"] in l]
    if len(si) != 1:
        fails.append("%s start x%d" % (b["label"], len(si)))
        continue
    s0 = si[0]
    e0 = None
    for i in range(s0, len(lines)):
        if b["end"] in lines[i]:
            e0 = i
            break
    if e0 is None:
        fails.append("%s end missing" % b["label"])
        continue
    base = re.match(r"[ \t]*", lines[s0]).group(0)
    new = [base + l for l in b["lines"]]
    lines[s0:e0 + 1] = new
    texts[b["file"]] = "\n".join(lines)
    print("blk  OK  %-46s L%d..%d  %d -> %d lines" % (b["label"], s0 + 1, e0 + 1, e0 - s0 + 1, len(new)))

# ---- project.godot InputMap physical keycodes
gp = texts["project.godot"]
for g in SPEC["godot_keys"]:
    pat = re.compile(r'(\n' + g["action"] + r'=\{\n"deadzone": 0\.5,\n"events": \[Object\(InputEventKey,[^\n]*?"physical_keycode":)(\d+)(,)')
    m = pat.findall(gp)
    if len(m) != 1 or int(m[0][1]) != g["from"]:
        fails.append("%s (found %s)" % (g["label"], m))
        continue
    gp = pat.sub(lambda mm: mm.group(1) + str(g["to"]) + mm.group(3), gp, count=1)
    print("key  OK  " + g["label"])
texts["project.godot"] = gp

if fails:
    print("\nFAILED (nothing written): " + "; ".join(fails))
    sys.exit(1)

for f in FILES:
    data = texts[f].encode("utf-8")
    old = os.path.getsize(os.path.join(ROOT, f))
    with open(os.path.join(ROOT, f), "wb") as fh:
        fh.write(data)
    print("wrote %-30s %7d -> %7d bytes" % (f, old, len(data)))
print("APPLY_OK")
