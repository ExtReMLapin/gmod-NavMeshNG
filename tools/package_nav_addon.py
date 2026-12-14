"""Package generated navmeshes as a Garry's Mod addon (NavMeshNG research).

For each <map>.nav given, builds <out>/<addon_name>/maps/<map>.nav + addon.json (+ an optional README.txt with the generation report and
the credits), then runs gmad to make <out>/<addon_name>.gma. Only .nav files and addon.json go in: gmad's whitelist accepts maps/*.nav
(checked: Facepunch/gmad AddonWhiteList.h, and a real gmad run on 2026-11-25). It never uploads anything.

Usage:
  python -I package_nav_addon.py --out <work>/navmesh-research/addons --name "Navmeshes: d1_trainstation_02" \
      --gmad "<garrysmod>/bin/gmad.exe" <work>/navmesh-research/generated/d1_trainstation_02_default.nav=d1_trainstation_02
  Each positional argument is <path to .nav>[=<map name>] (the map name defaults to the file name up to the first "_" tag, so pass it).
  --report <json>  copies a pipeline/analyser report into README.txt (numbers people can check).
  --one-per-map    one addon per map instead of one addon for all.
"""
import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys

TYPE = "servercontent"  # an addon.json "type" gmad accepts; a nav-only addon is not a map (it has no .bsp)


def slug(text):
    return re.sub(r"[^a-z0-9_]+", "_", text.lower()).strip("_")[:60] or "navmesh"


def build(out, name, items, gmad, report=None):
    folder = os.path.join(out, slug(name))
    if os.path.isdir(folder):
        shutil.rmtree(folder)
    os.makedirs(os.path.join(folder, "maps"))
    lines = [name, "", "Navigation meshes (.nav) only. The maps themselves are NOT included: install them separately.", ""]
    for nav, mapname in items:
        dst = os.path.join(folder, "maps", mapname + ".nav")
        shutil.copyfile(nav, dst)
        sha = hashlib.sha256(open(dst, "rb").read()).hexdigest()
        lines.append("maps/%s.nav  %d bytes  sha256 %s" % (mapname, os.path.getsize(dst), sha))
    if report:
        lines += ["", "Generation report:", json.dumps(json.load(open(report, encoding="utf-8")), indent=1)[:20000]]
    with open(os.path.join(folder, "addon.json"), "w", encoding="utf-8") as f:
        json.dump({"title": name, "type": TYPE, "tags": ["build"], "ignore": ["*.txt"]}, f, indent="\t")
    with open(os.path.join(out, slug(name) + "_README.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    gma = os.path.join(out, slug(name) + ".gma")
    if gmad:
        r = subprocess.run([gmad, "create", "-folder", folder, "-out", gma], capture_output=True, text=True)
        print(r.stdout[-400:], r.stderr[-400:])
        if r.returncode != 0 or not os.path.isfile(gma):
            sys.exit("gmad failed")
    return folder, gma


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("navs", nargs="+")
    ap.add_argument("--out", required=True)
    ap.add_argument("--name", default="Navmeshes")
    ap.add_argument("--gmad", default=None)
    ap.add_argument("--report", default=None)
    ap.add_argument("--one-per-map", action="store_true")
    a = ap.parse_args()
    items = []
    for arg in a.navs:
        path, _, mapname = arg.partition("=")
        mapname = mapname or os.path.basename(path).split(".")[0]
        items.append((path, mapname))
    os.makedirs(a.out, exist_ok=True)
    if a.one_per_map:
        for it in items:
            print(build(a.out, "%s (%s)" % (a.name, it[1]), [it], a.gmad, a.report))
    else:
        print(build(a.out, a.name, items, a.gmad, a.report))


if __name__ == "__main__":
    main()
