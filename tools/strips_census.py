#!/usr/bin/env python3
"""strips_census.py: NAVSOTA1 step R1 (+ the R2 / R3 prototypes and the R5 probe), MEASURE ONLY. Reads the dump of tools/strips_plan_job.lua and prints / writes the numbers.

  python -I tools/strips_census.py --dump <garrysmod>/data/navmeshng_strips/gm_lakeview_best.dat --nav <the engine's .nav of the same map> --cuts <..._cuts.json> --out result.json

Sections of the result :
  census      R1 (a): short sides, groups of 3+ parallel coplanar strips and what borders them
  coverage    R1 (c): the floor our cells cover, the floor the engine's mesh covers, areas per 1000 m2 by region
  bound       R1 (b): the minimum rectangle partition (S2) by component of linked cells, and by flat region
  prototypes  R2 largest-first (with and without the plane rule) and R3 cut-and-merge: area counts on the SAME cells, shape of the areas, by region
  search      R1 (d) proxy: A* over the area graph, nodes expanded and areas crossed, on pairs of cells (the same pairs for every decomposition)
  cuts        R5: what stands next to the strips (from strips_cuts_job.lua), per strip
Standard library + numpy + scipy. 
"""
import argparse
import json
import os
import sys
import time

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import strips_lib as S  # noqa: E402

REGION_NAMES = ["engine floor", "underwater (not engine floor)", "dry, not engine floor"]
Z_NAMES = ["engine floor", "z < -1000", "-1000 <= z < -500", "z >= -500, not engine floor"]


def regions(d, covered, water):
    """a region number per cell (-1 = not in the mesh). With the water file: 0 engine floor, 1 underwater and not engine floor, 2 dry and not engine floor. Without: by height."""
    z, rid, keep = d["z"], d["rid"], d["rects"]["keep"] == 1
    ok = rid > 0
    ok[ok] = keep[rid[ok] - 1]
    reg = np.full(len(z), -1)

    if water is not None:
        reg[ok] = 2
        reg[ok & (water > 0)] = 1
        names = list(REGION_NAMES)
    else:
        reg[ok & (z < -1000)] = 1
        reg[ok & (z >= -1000) & (z < -500)] = 2
        reg[ok & (z >= -500)] = 3
        names = list(Z_NAMES)

    if covered is not None:
        reg[ok & covered] = 0
    else:
        reg = np.where(reg > 0, reg - 1, reg)
        names = names[1:]

    return reg, ok, names


def pick_pairs(d, covered, n, lo, hi, seed):
    """n pairs of kept cells, lo..hi u apart in the plane, in the component of linked cells that holds the most engine-floor cells (else the largest), like walk_job.lua's pairs of areas"""
    cells, lab, ncomp = S.components(d, None)
    score = np.bincount(lab, weights=(covered[cells] if covered is not None else np.ones(len(cells))), minlength=ncomp)
    main = np.argmax(score)
    pool = cells[lab == main]

    if covered is not None:
        sub = pool[covered[pool]]
        pool = sub if len(sub) > 100 else pool

    rnd = np.random.RandomState(seed)
    out = []
    tries = 0

    while len(out) < n and tries < 100000:
        tries += 1
        a, b = int(pool[rnd.randint(len(pool))]), int(pool[rnd.randint(len(pool))])
        dist = np.hypot(d["ix"][a] - d["ix"][b], d["iy"][a] - d["iy"][b]) * d["cell"]

        if lo < dist < hi:
            out.append((a, b))

    return out


def cells_from_positions(d, pts, grid=None):
    """the cell nearest to each world position (x, y, z): the column of the rounded grid index, the floor closest to z, looking at the nine columns around"""
    g = grid or S.Grid(d["ix"], d["iy"], d["z"])
    out = []

    for x, y, z in pts:
        best, bd = -1, 1e18

        for dx in (0, -1, 1):
            for dy in (0, -1, 1):
                k = (int(round(x / d["cell"])) + dx + 32768) * 65536 + (int(round(y / d["cell"])) + dy + 32768)
                i = np.searchsorted(g.skey, k, "left")

                while i < len(g.skey) and g.skey[i] == k:
                    c = int(g.order[i])
                    dd = abs(float(d["z"][c]) - z) + 8 * (abs(dx) + abs(dy))

                    if dd < bd:
                        best, bd = c, dd

                    i += 1

        out.append(best)

    return out


def summarize_search(r):
    f = [i for i, v in enumerate(r["found"]) if v]
    e = np.array([r["expanded"][i] for i in f])
    c = np.array([r["crossed"][i] for i in f])
    ln = np.array([r["length"][i] for i in f])

    return {"pairs": len(r["found"]), "found": len(f), "expanded_median": float(np.median(e)) if len(f) else 0, "expanded_mean": float(e.mean()) if len(f) else 0, "expanded_p95": float(np.percentile(e, 95)) if len(f) else 0,
            "crossed_median": float(np.median(c)) if len(f) else 0, "crossed_mean": float(c.mean()) if len(f) else 0, "length_mean": float(ln.mean()) if len(f) else 0}


def cuts_report(path, d, reg, names):
    j = json.load(open(path))
    strips = j["strips"]
    rects = d["rects"]
    out = {"summary": j["summary"], "strips": len(strips)}
    obstacle = lambda k: k.startswith(("void_", "blk_")) or k in ("curb", "ledge", "dropped")  # noqa: E731
    isprop = lambda k: k.endswith("static_prop")  # noqa: E731
    ismovable = lambda k: k.endswith("phys_prop")  # noqa: E731
    cnt = {"has_open_long_side": 0, "no_open_long_side": 0, "static_prop_cut": 0, "movable_prop_cut": 0, "brush_cut": 0, "curb_cut": 0, "ledge_cut": 0, "nofloor_cut": 0, "cap_end": 0, "plane_drift": 0,
           "only_obstacle_sides": 0}
    only = {}

    for s in strips:
        L = s["L"] if isinstance(s["L"], dict) else {}   # an empty Lua table is saved as []
        E = s["E"] if isinstance(s["E"], dict) else {}
        s["L"], s["E"] = L, E
        openl = L.get("open_cover", 0) + L.get("open_plane", 0)
        cnt["has_open_long_side" if openl else "no_open_long_side"] += 1
        allc = {}

        for t in (L, E):
            for k, v in t.items():
                allc[k] = allc.get(k, 0) + v

        if any(isprop(k) for k in allc):
            cnt["static_prop_cut"] += 1

        if any(ismovable(k) for k in allc):
            cnt["movable_prop_cut"] += 1

        if any(k.endswith("brush") or k.endswith("displacement") or k.endswith("func_ent") or k.endswith("door") for k in allc):
            cnt["brush_cut"] += 1

        if "curb" in allc:
            cnt["curb_cut"] += 1

        if "ledge" in allc:
            cnt["ledge_cut"] += 1

        if "void_nofloor" in allc or "void_steep" in allc:
            cnt["nofloor_cut"] += 1

        if "cap" in E:
            cnt["cap_end"] += 1

        if L.get("open_plane", 0) or E.get("open_plane", 0):
            cnt["plane_drift"] += 1

        # a strip whose neighbours are ONLY obstacles (no other area of the same floor next to it at all)
        if not (allc.get("open_cover", 0) or allc.get("open_plane", 0)):
            cnt["only_obstacle_sides"] += 1

        # the dominant stopper of the whole strip: the class with the most sides among the non-open ones, or open_cover when nothing else exists
        non_open = {k: v for k, v in allc.items() if k not in ("open_cover",)}
        key = max(non_open.items(), key=lambda kv: kv[1])[0] if non_open else "open_cover"
        only[key] = only.get(key, 0) + 1

    out["strip_counts"] = cnt
    out["dominant_non_open_class"] = dict(sorted(only.items(), key=lambda kv: -kv[1]))

    if reg is not None:
        # the region of each area = the region most of its cells are in (one pass over the cells, not one per strip)
        rid = d["rid"]
        m = (rid > 0) & (reg >= 0)
        tab = np.zeros((len(rects) + 1, len(names)), np.int64)
        np.add.at(tab, (rid[m], reg[m]), 1)
        rid_reg = {s["r"]: (int(tab[s["r"]].argmax()) if tab[s["r"]].sum() else -1) for s in strips}

        by = {}

        for s in strips:
            nm = names[rid_reg[s["r"]]] if rid_reg[s["r"]] >= 0 else "none"
            b = by.setdefault(nm, {"strips": 0, "has_open_long_side": 0})
            b["strips"] += 1
            b["has_open_long_side"] += 1 if (s["L"].get("open_cover", 0) + s["L"].get("open_plane", 0)) else 0

        out["by_region"] = by

    return out


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--dump", required=True)
    ap.add_argument("--nav", help="the engine's .nav of the same map (the shipped mesh or a backup of it)")
    ap.add_argument("--cuts", help="the JSON written by strips_cuts_job.lua")
    ap.add_argument("--water", help="the file written by strips_water_job.lua (one byte per cell)")
    ap.add_argument("--out", help="write the whole result here (JSON)")
    ap.add_argument("--no-prototypes", action="store_true")
    ap.add_argument("--pairs", type=int, default=30)
    ap.add_argument("--pairs-json", help="start/goal positions [[x, y, z, x, y, z], ...] (strips_search_job.lua save_pairs): used instead of random pairs for the short pairs")
    ap.add_argument("--save-owners", help="folder: save the cell -> area arrays of every decomposition (npy)")
    a = ap.parse_args(argv)
    t0 = time.time()
    res = {"dump": os.path.basename(a.dump)}
    d = S.read_dump(a.dump)
    keep = d["rects"]["keep"] == 1
    res["cells_sampled"] = int(len(d["ix"]))
    res["areas_kept"] = int(keep.sum())
    print("cells %d, rects %d, kept %d" % (len(d["ix"]), len(d["rects"]), keep.sum()), flush=True)
    res["census"] = S.census(d)
    covered = None

    if a.nav:
        nav = S.read_nav(a.nav)
        covered = S.cover_by_nav(d, nav)
        sq = d["cell"] ** 2 / 1550.0031
        okc = d["rid"] > 0
        okc[okc] = keep[d["rid"][okc] - 1]
        res["coverage"] = {"engine_areas": nav["n"], "engine_m2": nav["surface"] / 1550.0031, "engine_per1000m2": nav["n"] / (nav["surface"] / 1550.0031 / 1000), "our_cells_m2": float(okc.sum() * sq),
                           "our_cells_on_engine_floor_m2": float((covered & okc).sum() * sq), "share_cells_on_engine_floor": float((covered & okc).sum() / okc.sum())}

    water = np.fromfile(a.water, dtype=np.uint8) if a.water else None

    if water is not None and len(water) != len(d["ix"]):
        raise SystemExit("the water file has %d cells, the dump %d" % (len(water), len(d["ix"])))

    regn, okc, names = regions(d, covered, water)
    own0 = np.where(okc, d["rid"], 0).astype(np.int32)
    if water is not None:
        res["water"] = {"cells_feet_in_water": int((water[okc] > 0).sum()), "cells_body_under": int((water[okc] > 1).sum()), "share_cells_in_water": float((water[okc] > 0).mean())}

    res["shape_current"] = S.shape_table(d, own0, regn, names)
    print("census done %.0fs" % (time.time() - t0), flush=True)
    # (b) bound
    b = S.bound_for_dump(d, None)
    b.pop("big", None)
    bf = S.bound_for_dump(d, 2.0)
    bf.pop("big", None)
    res["bound"] = {"link_components": b, "flat_regions_2u": bf}

    if covered is not None:
        on = np.flatnonzero(okc & covered)
        rr = S.bound_for_dump(d, None, sel=on)
        rr.pop("big", None)
        res["bound"]["engine_floor_only"] = rr

    print("bound done %.0fs" % (time.time() - t0), flush=True)
    owners = {"current": own0}

    if not a.no_prototypes:
        r2 = S.largest_first_dump(d)
        owners["R2 largest-first (plane 5 u)"] = r2.pop("owner")
        r2.pop("boxes")
        r2np = S.largest_first_dump(d, tol=1e9)
        owners["R2 largest-first (no plane rule)"] = r2np.pop("owner")
        r2np.pop("boxes")
        r3 = S.cut_and_merge(d)
        owners["R3 cut and merge"] = r3.pop("owner")
        r3.pop("boxes")
        res["prototypes"] = {"R2_plane": r2, "R2_noplane": r2np, "R3": r3}
        res["shape"] = {k: S.shape_table(d, v, regn, names) for k, v in owners.items()}
        print("prototypes done %.0fs" % (time.time() - t0), flush=True)

    # (d) proxy: A* on the area graph, on the SAME cell pairs for every decomposition; only the pairs found in every graph are summed
    if a.pairs_json:
        pj = json.load(open(a.pairs_json))
        cs = cells_from_positions(d, [(p[0], p[1], p[2]) for p in pj])
        cg = cells_from_positions(d, [(p[3], p[4], p[5]) for p in pj])
        pairs_a = [(s_, g_) for s_, g_ in zip(cs, cg) if s_ >= 0 and g_ >= 0]
    else:
        pairs_a = pick_pairs(d, covered, a.pairs, 300, 2500, 4242)

    runs = {}

    for name, own in owners.items():
        g = S.rect_graph(d, own)
        runs[name] = (S.search_cost(d, pairs_a, graph=g), len(g["ids"]), int(sum(len(x) for x in g["adj"])))

    ok = [all(r[0]["found"][i] for r in runs.values()) for i in range(len(pairs_a))]
    srch = {}

    for name, (r, nn, ne) in runs.items():
        sub = {k: [v[i] for i in range(len(pairs_a)) if ok[i]] for k, v in r.items()}
        srch[name] = dict(summarize_search(sub), nodes=nn, edges=ne, pairs_asked=len(pairs_a), pairs_found_in_all=int(sum(ok)))

    res["search"] = srch
    res["virtual_blocks"] = {"current_2u": S.virtual_blocks(d, 2.0), "current_5u": S.virtual_blocks(d, 5.0)}
    # the same rule on the prototypes' areas is not possible (they are cell sets, not the dump's boxes): R4 is a sidecar of the mesh we ship, so only `current` counts
    print("search done %.0fs" % (time.time() - t0), flush=True)

    if a.cuts:
        res["cuts"] = cuts_report(a.cuts, d, regn, names)

    if a.save_owners:
        os.makedirs(a.save_owners, exist_ok=True)

        for k, v in owners.items():
            np.save(os.path.join(a.save_owners, k.replace(" ", "_").replace("(", "").replace(")", "") + ".npy"), v)

    res["seconds"] = round(time.time() - t0, 1)

    if a.out:
        with open(a.out, "w", encoding="utf-8") as f:
            json.dump(res, f, indent=1, default=lambda o: o.item() if hasattr(o, "item") else str(o))

    print(json.dumps(res, indent=1, default=lambda o: o.item() if hasattr(o, "item") else str(o)))

    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
