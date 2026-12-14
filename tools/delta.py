#!/usr/bin/env python3
"""Delta between two analyser results (tools/analyse.lua JSON): the engine's mesh against ours (a post-process, a rebuild, a Lua generator).

    python tools/delta.py A.json B.json [--cell 50] [--top 15] [--md]

Prints, for every defect class of the analyser: the count in A and in B, the change, the rate per 1000 areas (so two meshes of a different size
compare fairly), and, for the classes that carry positions, how many offending spots of A are GONE in B (fixed), how many are NEW in B
and how many stay. Spots are matched by position snapped to a grid of --cell units (area ids differ between two meshes); two spots in neighbouring
grid cells are the SAME spot (a spot that moves one unit across a rounding boundary is not fixed-and-new).
Also compares the size of the mesh, its largest connected part and the engine-path statistics when both files have them.
EXIT CODE (a CI gate can rely on it): 0 = no regression; 1 = a REAL regression: a class whose rate per 1000 areas went UP and that has new spots;
2 = the tool could not run (missing file, bad JSON, any other exception: nothing was compared).
No game needed: it reads two JSON files. Concepts only; standard library only.
"""
import argparse
import json
import sys


def first_vec(entry):
    """The first [x, y, z] of a list entry (area id, other id, [x, y, z], ...), or None."""
    if isinstance(entry, list):
        if len(entry) == 3 and all(isinstance(v, (int, float)) for v in entry):
            return entry
        for sub in entry:
            v = first_vec(sub)
            if v is not None:
                return v
    return None


def spots(entries, cell):
    out = set()
    for e in entries:
        v = first_vec(e)
        if v is not None:
            out.add((round(v[0] / cell), round(v[1] / cell), round(v[2] / cell)))
    return out


def near(spot, others):
    """True when `others` holds a spot in the same grid cell as `spot` or in one of the 26 cells around it."""
    x, y, z = spot
    for dx in (-1, 0, 1):
        for dy in (-1, 0, 1):
            for dz in (-1, 0, 1):
                if (x + dx, y + dy, z + dz) in others:
                    return True
    return False


def fmt(v):
    return f"{v:.1f}" if isinstance(v, float) else str(v)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("a")
    ap.add_argument("b")
    ap.add_argument("--cell", type=float, default=50.0, help="grid used to match offending spots between the two meshes (default 50 u)")
    ap.add_argument("--top", type=int, default=0, help="keep only the N classes with the largest absolute change (default all)")
    ap.add_argument("--md", action="store_true", help="markdown table")
    args = ap.parse_args()

    try:
        with open(args.a, encoding="utf-8") as f:
            A = json.load(f)
        with open(args.b, encoding="utf-8") as f:
            B = json.load(f)
    except (OSError, ValueError) as e:
        print(f"delta.py: cannot read the analyser results: {e}", file=sys.stderr)
        return 2
    ca, cb = A.get("counts", {}), B.get("counts", {})
    na, nb = max(A.get("areas", 1), 1), max(B.get("areas", 1), 1)
    la, lb = A.get("lists", {}), B.get("lists", {})

    head = ("class", "A", "B", "change", "A /1000", "B /1000", "fixed", "new", "stay")
    rows = []

    for k in sorted(set(ca) | set(cb)):
        a, b = ca.get(k, 0), cb.get(k, 0)
        sa, sb = spots(la.get(k, []), args.cell), spots(lb.get(k, []), args.cell)
        has = bool(la.get(k)) or bool(lb.get(k))
        fixed = sum(1 for v in sa if not near(v, sb)) if has else "-"
        new = sum(1 for v in sb if not near(v, sa)) if has else "-"
        stay = sum(1 for v in sa if near(v, sb)) if has else "-"
        rows.append((k, a, b, b - a, round(a * 1000 / na, 1), round(b * 1000 / nb, 1), fixed, new, stay))

    rows.sort(key=lambda r: -abs(r[5] - r[4]))
    if args.top:
        rows = rows[: args.top]

    def line(cells):
        if args.md:
            return "| " + " | ".join(fmt(c) for c in cells) + " |"
        return "  ".join(fmt(c).rjust(w) for c, w in zip(cells, widths))

    widths = [max(len(fmt(r[i])) for r in rows + [head]) for i in range(len(head))]
    print(f"A = {args.a}\nB = {args.b}\n")
    print(f"areas: {A.get('areas')} -> {B.get('areas')}   links: {A.get('links')} -> {B.get('links')}   "
          f"main part: {A.get('main_component')} -> {B.get('main_component')}   strongly connected: {A.get('scc_main_pct')}% -> {B.get('scc_main_pct')}%")
    print(f"analysis seconds: {A.get('seconds')} -> {B.get('seconds')}\n")
    print(line(head))
    if args.md:
        print("|" + "---|" * len(head))
    for r in rows:
        print(line(r))

    pa, pb = A.get("paths"), B.get("paths")
    if isinstance(pa, dict) and isinstance(pb, dict):
        print("\nengine paths (random pairs in the main part):")
        for k in sorted(set(pa) | set(pb)):
            if isinstance(pa.get(k), (int, float)) or isinstance(pb.get(k), (int, float)):
                print(f"  {k}: {pa.get(k)} -> {pb.get(k)}")

    # a real regression: the RATE per 1000 areas went up (an absolute count always grows with the size of the mesh) and there are new spots
    worse = [r for r in rows if r[5] > r[4] and r[7] not in ("-", 0)]
    if worse:
        print("\nREGRESSIONS (rate per 1000 up, new spots in B): " + ", ".join(f"{r[0]} +{r[7]}" for r in worse))
        return 1
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as e:  # nothing was compared: never the exit code of a regression
        print(f"delta.py: {type(e).__name__}: {e}", file=sys.stderr)
        sys.exit(2)
