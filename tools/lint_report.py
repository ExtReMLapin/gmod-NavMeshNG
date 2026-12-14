"""Report and top-down picture of a navmesh lint run (tests/jobs/navmesh_lint_job.lua, agent fmesh, NM-16).

Usage: python -I tools/lint_report.py <run.json> [<out.png>] [--size 2000] [--box x0,y0,x1,y1] [--around x,y,r] [--zmin z] [--zmax z]
Prints the summary (areas, areas per 1000 m^2, tiny share, touching pairs and unlinked ones by class, why) and, with <out.png>, draws every area
(blue, darker = higher; tiny areas in light orange), the unlinked touching pairs that a soldier can walk (DEFECTS, red, thick) and those a wall or a door
explains (grey ticks), and the overlapping footprints (magenta). Needs Pillow for the picture only. Reads only the JSON (no game).
"""
import json
import sys

CLASSES = ["flat", "step", "stairs", "drop", "tiny"]


def summary(run):
    s = run.get("size") or {}
    lines = []
    lines.append("%s  mode %s  tag %s" % (run.get("map"), run.get("mode"), (run.get("args") or {}).get("tag")))
    lines.append("areas %d  floor %.0f m2  areas per 1000 m2 %.1f  median %.0f u2  tiny (side <= 30 u) %d (%.1f %%)  overlaps %s" % (
        s.get("areas", 0), s.get("m2", 0), s.get("per1000m2", 0), s.get("median", 0), s.get("tiny", 0), 100 * s.get("tinyShare", 0), run.get("overlaps")))
    lines.append("touching pairs %s  linked %s  unlinked defects %s  explained %s" % (run.get("pairs"), run.get("linked"), run.get("defects"), run.get("explained")))
    bc = run.get("byClass") or {}
    for c in CLASSES:
        b = bc.get(c) or {}
        n = b.get("pairs", 0)
        lines.append("  %-6s pairs %6d  unlinked %5d  defects %5d (%.2f %%)  explained %5d %s" % (
            c, n, b.get("unlinked", 0), b.get("defect", 0), 100.0 * b.get("defect", 0) / n if n else 0, b.get("explained", 0), json.dumps(b.get("why") or {})))
    gw = run.get("genWhy") or {}
    if gw:
        lines.append("  generator's reason (class/why/gen): " + ", ".join("%s %d" % (k, v) for k, v in sorted(gw.items(), key=lambda kv: -kv[1])))
    p = run.get("plan")
    if p:
        lines.append("  plan: cells %s rects %s kept %s seconds %.1f peak %.0f MB merged %s touchLinks %s" % (
            p.get("cells"), p.get("rects"), p.get("kept"), p.get("seconds", 0), (p.get("peakKB") or 0) / 1024, p.get("merged"), p.get("touchLinks")))
    return "\n".join(lines)


def draw(run, dst, size=2000, box=None, zr=None):
    from PIL import Image, ImageDraw  # imported here so the summary works without Pillow

    rects = run.get("rects") or []
    if zr:
        rects = [r for r in rects if zr[0] <= r[4] <= zr[1]]
    if box is None:
        xs = [r[0] for r in rects] + [r[2] for r in rects]
        ys = [r[1] for r in rects] + [r[3] for r in rects]
        box = [min(xs), min(ys), max(xs), max(ys)]
    x0, y0, x1, y1 = box
    scale = size / max(x1 - x0, y1 - y0, 1)
    w, h = int((x1 - x0) * scale) + 1, int((y1 - y0) * scale) + 1
    img = Image.new("RGB", (w, h + 60), (255, 255, 255))
    d = ImageDraw.Draw(img)

    def px(x, y):
        return (x - x0) * scale, (y1 - y) * scale  # north (+y) up

    def inbox(x, y):
        return x0 <= x <= x1 and y0 <= y <= y1

    zs = [r[4] for r in rects] or [0]
    zmin, zmax = min(zs), max(zs)
    for r in rects:
        if r[2] < x0 or r[0] > x1 or r[3] < y0 or r[1] > y1:
            continue
        t = 0 if zmax == zmin else (r[4] - zmin) / (zmax - zmin)
        tiny = (r[2] - r[0]) <= 30 or (r[3] - r[1]) <= 30
        c = (255, 214, 170) if tiny else (int(150 - 110 * t), int(180 - 120 * t), 255)
        a, b = px(r[0], r[3]), px(r[2], r[1])
        d.rectangle([a, b], fill=c, outline=(60, 60, 90))
    for o in run.get("overlapList") or []:
        if inbox(o["x"], o["y"]) and (not zr or zr[0] <= o["z"] <= zr[1]):
            x, y = px(o["x"], o["y"])
            d.rectangle([x - 4, y - 4, x + 4, y + 4], outline=(220, 0, 220), width=2)
    for u in run.get("unlinked") or []:
        if not inbox(u["x"], u["y"]) or (zr and not (zr[0] <= u["z"] <= zr[1])):
            continue
        half = max(u.get("width", 4) / 2, 3)
        if u.get("axis") == "x":
            a, b = px(u["x"], u["y"] - half), px(u["x"], u["y"] + half)
        else:
            a, b = px(u["x"] - half, u["y"]), px(u["x"] + half, u["y"])
        if u.get("why") is None:
            d.line([a, b], fill=(230, 0, 0), width=max(3, int(4 * scale)))
            cx, cy = (a[0] + b[0]) / 2, (a[1] + b[1]) / 2
            d.ellipse([cx - 5, cy - 5, cx + 5, cy + 5], outline=(230, 0, 0), width=2)
        else:
            d.line([a, b], fill=(120, 120, 120), width=2)
    s = run.get("size") or {}
    d.text((10, h + 6), "%s %s: %d areas, %.1f per 1000 m2, tiny %.1f %%, unlinked walkable pairs (red) %s, explained (grey) %s, overlaps (magenta) %s" % (
        run.get("map"), (run.get("args") or {}).get("tag") or run.get("mode"), s.get("areas", 0), s.get("per1000m2", 0), 100 * s.get("tinyShare", 0),
        run.get("defects"), run.get("explained"), run.get("overlaps")), fill=(0, 0, 0))
    d.text((10, h + 26), "blue: areas (darker = higher), light orange: a side <= 30 u; north up; box %.0f %.0f %.0f %.0f" % (x0, y0, x1, y1), fill=(0, 0, 0))
    img.save(dst)
    return w, h


def main(argv):
    src = argv[0]
    dst = None
    size, box, zr = 2000, None, None
    zmin = zmax = None
    i = 1
    if len(argv) > 1 and not argv[1].startswith("--"):
        dst = argv[1]
        i = 2
    while i < len(argv):
        if argv[i] == "--size":
            size = int(argv[i + 1]); i += 2
        elif argv[i] == "--box":
            box = [float(v) for v in argv[i + 1].split(",")]; i += 2
        elif argv[i] == "--around":
            x, y, r = [float(v) for v in argv[i + 1].split(",")]
            box = [x - r, y - r, x + r, y + r]; i += 2
        elif argv[i] == "--zmin":
            zmin = float(argv[i + 1]); i += 2
        elif argv[i] == "--zmax":
            zmax = float(argv[i + 1]); i += 2
        else:
            raise SystemExit("unknown argument " + argv[i])
    if zmin is not None or zmax is not None:
        zr = (zmin if zmin is not None else -1e9, zmax if zmax is not None else 1e9)
    run = json.load(open(src, encoding="utf-8"))
    print(summary(run))
    if dst:
        print(dst, draw(run, dst, size, box, zr))


if __name__ == "__main__":
    if len(sys.argv) < 2:
        print(__doc__)
        raise SystemExit(2)
    main(sys.argv[1:])
