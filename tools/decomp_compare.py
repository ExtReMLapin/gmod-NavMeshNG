#!/usr/bin/env python3
"""decomp_compare.py: NAVSOTA1 R2 / NAVSHAPE2 (measure only). Compares the dumps of tools/strips_plan_job.lua of ONE map made with different decompositions (the same sampled cells, the
generator's own kept rectangles, door frames, EdgeRows, MergeFlat and the rest of the pipeline included, so the numbers are the product's, not a prototype's).

  python -I tools/decomp_compare.py --pairs-json <gm_construct_pairs.json> best=<data>/navmeshng_strips/gm_construct_best.dat largest=<...>_largest.dat [--out result.json]

For each dump: kept areas, short side 1 and <= 2 cells, aspect over 8, long side at the cap, the share of the floor lying in strips (short side <= 2), floor in m2, and the A* proxy of
strips_lib.search_cost (nodes expanded and areas crossed with the engine's centre-to-centre step cost; checked against the game) on the same
start / goal pairs (strips_search_job.lua save_pairs), only the pairs found in every graph. Standard library + numpy + scipy.
"""
import argparse
import json
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import strips_lib as S  # noqa: E402
import strips_census as C  # noqa: E402


def shape(d):
    rects = d["rects"]
    keep = rects["keep"] == 1
    short, long_, w, h = S._short_long(rects)
    area = (w * h).astype(float)
    cell = d["cell"]
    k = np.flatnonzero(keep)
    floor = float((area[k] * cell * cell).sum()) / 1e6
    strips = k[short[k] <= 2]
    return {"areas": int(len(k)), "short_1": int((short[k] == 1).sum()), "short_le2": int((short[k] <= 2).sum()), "short_le2_pct": round(100.0 * len(strips) / max(len(k), 1), 1),
            "aspect_gt8": int((long_[k] > 8 * short[k]).sum()), "long_at_cap": int((long_[k] >= S.CAP).sum()), "floor_m2": round(floor * 1e6 / 1e6, 0),
            "floor_in_strips_pct": round(100.0 * float(area[strips].sum()) / max(float(area[k].sum()), 1), 1), "cells_per_area": round(float(area[k].sum()) / max(len(k), 1), 1)}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--pairs-json")
    ap.add_argument("--out")
    ap.add_argument("dumps", nargs="+", help="name=path")
    a = ap.parse_args()
    ds = {}

    for item in a.dumps:
        name, path = item.split("=", 1)
        ds[name] = S.read_dump(path)

    res = {name: {"shape": shape(d)} for name, d in ds.items()}

    if a.pairs_json:
        pj = json.load(open(a.pairs_json))
        first = next(iter(ds.values()))
        # the cells are the same in every dump (same sampling): the pairs are looked up once
        cs = C.cells_from_positions(first, [(p[0], p[1], p[2]) for p in pj])
        cg = C.cells_from_positions(first, [(p[3], p[4], p[5]) for p in pj])
        pairs = [(s_, g_) for s_, g_ in zip(cs, cg) if s_ >= 0 and g_ >= 0]
        runs = {}

        for name, d in ds.items():
            g = S.rect_graph(d)
            runs[name] = (S.search_cost(d, pairs, graph=g), len(g["ids"]), int(sum(len(x) for x in g["adj"])))

        ok = [all(r[0]["found"][i] for r in runs.values()) for i in range(len(pairs))]

        for name, (r, nn, ne) in runs.items():
            sub = {k: [v[i] for i in range(len(pairs)) if ok[i]] for k, v in r.items()}
            res[name]["search"] = dict(C.summarize_search(sub), nodes=nn, edges=ne, pairs_asked=len(pairs), pairs_found_in_all=int(sum(ok)))

    print(json.dumps(res, indent=1))

    if a.out:
        json.dump(res, open(a.out, "w"), indent=1)


if __name__ == "__main__":
    main()
