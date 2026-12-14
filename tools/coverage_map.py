"""Top-down map of a coverage-causes run (tests/jobs/navmesh_coverage_causes_job.lua, agent fcoverage, NM-15).

Usage: python -I tools/coverage_map.py <run.json> <out.png> [--size 2000] [--box x0,y0,x1,y1]
Draws the engine's areas (light grey), our kept areas (blue, darker = higher), and every engine floor point our plan misses, coloured by cause.
Needs Pillow. Reads only the JSON (no game).
"""
import json
import sys

COLOURS = {
    "edge": (255, 200, 0),
    "dropped": (160, 0, 200),
    "plane": (0, 200, 200),
    "nofit": (230, 0, 0),
    "island": (0, 170, 0),
    "tiny": (120, 60, 0),
}


def main(argv):
    from PIL import Image, ImageDraw  # imported here so --help works without Pillow

    src, dst = argv[0], argv[1]
    size = 2000
    box = None
    i = 2
    while i < len(argv):
        if argv[i] == "--size":
            size = int(argv[i + 1]); i += 2
        elif argv[i] == "--box":
            box = [float(v) for v in argv[i + 1].split(",")]; i += 2
        else:
            raise SystemExit("unknown argument " + argv[i])
    run = json.load(open(src, encoding="utf-8"))
    eng = run.get("engineRects") or []
    ours = run.get("ourRects") or []
    if box is None:
        xs = [r[0] for r in eng] + [r[2] for r in eng]
        ys = [r[1] for r in eng] + [r[3] for r in eng]
        box = [min(xs), min(ys), max(xs), max(ys)]
    x0, y0, x1, y1 = box
    scale = size / max(x1 - x0, y1 - y0)
    w, h = int((x1 - x0) * scale) + 1, int((y1 - y0) * scale) + 1
    img = Image.new("RGB", (w, h), (255, 255, 255))
    d = ImageDraw.Draw(img)

    def px(x, y):
        return (x - x0) * scale, (y1 - y) * scale  # north (+y) up

    zs = [r[4] for r in ours] or [0]
    zmin, zmax = min(zs), max(zs)
    for r in eng:
        a, b = px(r[0], r[3]), px(r[2], r[1])
        d.rectangle([a, b], fill=(225, 225, 225), outline=(190, 190, 190))
    for r in ours:
        t = 0 if zmax == zmin else (r[4] - zmin) / (zmax - zmin)
        c = (int(140 - 110 * t), int(170 - 120 * t), 255)
        a, b = px(r[0], r[3]), px(r[2], r[1])
        d.rectangle([a, b], fill=c)
    for m in run.get("missedList") or []:
        x, y = px(m["pos"][0], m["pos"][1])
        c = COLOURS.get(m.get("cause"), (0, 0, 0))
        d.ellipse([x - 4, y - 4, x + 4, y + 4], fill=c, outline=(0, 0, 0))
    # legend
    ly = 10
    for name, c in COLOURS.items():
        d.rectangle([10, ly, 26, ly + 16], fill=c, outline=(0, 0, 0))
        d.text((32, ly + 2), name, fill=(0, 0, 0))
        ly += 22
    d.text((10, ly + 4), "grey: engine areas, blue: ours (darker = higher)", fill=(0, 0, 0))
    img.save(dst)
    print(dst, w, h)


if __name__ == "__main__":
    if len(sys.argv) < 3:
        print(__doc__)
        raise SystemExit(2)
    main(sys.argv[1:])
