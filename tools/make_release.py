#!/usr/bin/env python3
"""make_release.py: builds the folder of the PUBLIC RELEASE of navmeshng, ready for gmad (NAVRELEASE1, 2026-12-13; stdlib only, no game).

  python -I tools/make_release.py --out <out>/navmeshng [--navs <farm>/navs] [--manifest path] [--name "NavMeshNG"] [--gmad path/to/gmad.exe] [--repo <repo>]

It copies ONLY the files of the release list (lua/navmeshng/files_release.lua) and what they include, the autorun, the manifest of the shipped meshes and every `<map>.nav` found in the folder
given by --navs (they go to maps/<map>.nav of the package), writes the release list as lua/navmeshng/files.lua (the autorun of the addon reads that name), an addon.json and a README.txt (how to install
it, what the boot line means), then prints the total size and the size of every file. No menu, no window, no 3D comparison, no dev job, no test: it refuses to build when one of those is in the list.
With --gmad it runs `gmad create` on the folder (the .gma lands next to it). It never uploads anything.
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))

LIST_FILE = "lua/navmeshng/files_release.lua"
AUTORUN = "lua/autorun/navmeshng_init.lua"
MANIFEST = "lua/navmeshng_navshipped/manifest.lua"
# a file of any of these never goes in a release (the menu, the window, the comparison, the soldier's list of commands, the diagnostic note, the dev jobs and tests)
FORBIDDEN = ["cl_menu", "navmeshng/menu.lua", "sv_menu", "cl_navgui", "sv_navgui", "sh_navgui", "cl_navdiff", "sv_navdiff", "sh_navdiffsel", "sh_commands", "sv_navnote", "cl_navnote",
             "/tests/", "/jobs/", "_job.lua", "_test.lua"]
STR = re.compile(r'"([^"]+)"')
INCLUDE = re.compile(r'(?:include|NavMeshNG\.Include)\s*\(\s*"([^"]+\.lua)"\s*\)')


def read(path):
    with open(path, "rb") as f:
        return f.read()


def parse_list(text):
    """-> (FILES {name: file}, LISTS {kind: [entry]}) from the text of files_release.lua."""
    files_block = re.search(r"R\.FILES\s*=\s*\{(.*?)\n\}", text, re.S)
    lists_block = re.search(r"R\.LISTS\s*=\s*\{(.*?)\n\}\n", text, re.S)
    if not files_block or not lists_block:
        raise SystemExit("make_release: %s has no R.FILES / R.LISTS table" % LIST_FILE)
    files = {}
    for line in files_block.group(1).split("\n"):
        code = line.split("--")[0]
        m = re.match(r'\s*(\w+)\s*=\s*"([^"]+)"', code)
        if m:
            files[m.group(1)] = m.group(2)
    lists = {}
    for kind in ("core", "shared", "client", "server"):
        m = re.search(r"\b%s\s*=\s*\{(.*?)\n\t\}" % kind, lists_block.group(1), re.S)
        if not m:
            raise SystemExit("make_release: the list '%s' is missing in %s" % (kind, LIST_FILE))
        entries = []
        for line in m.group(1).split("\n"):
            code = line.split("--")[0]
            entries += STR.findall(code)
        lists[kind] = entries
    return files, lists


def release_files(repo):
    """The paths (relative to the repository, forward slashes) the package holds from nav/lua, in a stable order, and the notes about what was added by include."""
    text = read(os.path.join(repo, *LIST_FILE.split("/"))).decode("utf8").replace("\r\n", "\n")
    files, lists = parse_list(text)
    out, notes = [], []

    def add(rel):
        for bad in FORBIDDEN:
            if bad in "/" + rel:
                raise SystemExit("make_release: %s is in the release but matches the forbidden '%s' (no menu, window, comparison, job or test in a release)" % (rel, bad))
        if rel not in out:
            out.append(rel)

    for kind in ("core", "shared", "client", "server"):
        for entry in lists[kind]:
            if entry in files:
                add("lua/navmeshng/navgen/" + files[entry])
            else:
                add("lua/" + entry)
    # the helpers that load on first use (NavMeshNG.Require) are in R.FILES, not always in the lists
    for name in sorted(files):
        add("lua/navmeshng/navgen/" + files[name])
    add(AUTORUN)
    add(MANIFEST)
    # the files that the files of the list include (the generator includes its attributes, quality and largest-rectangle files, the stair reader includes the lint): a closure
    i = 0
    while i < len(out):
        rel = out[i]
        i += 1
        path = os.path.join(repo, *rel.split("/"))
        if not os.path.isfile(path):
            raise SystemExit("make_release: %s is in the list but does not exist" % rel)
        for inc in INCLUDE.findall(read(path).decode("utf8", "replace")):
            cand = "lua/" + inc
            if inc == "navmeshng/files.lua":
                continue  # the package carries the release list under this name (written by build)
            if os.path.isfile(os.path.join(repo, *cand.split("/"))) and cand not in out:
                add(cand)
                notes.append("%s is included by %s" % (cand, rel))
    return out, notes, files, lists


def readme(name, navs, lists):
    nav_line = ("This package carries %d ready-made navmesh(es) (maps/<map>.nav): %s." % (len(navs), ", ".join(sorted(navs)))) if navs else "This package carries no ready-made navmesh: every map is generated on its first start."
    return """%(name)s: the navmesh of your server, made by the server.

WHAT IT DOES
When a map starts, the addon looks at the navigation mesh the game loaded. A navigation mesh (a "navmesh") is the map of the places a bot or a NextBot may walk. If the map has none, or the one
it has was not made by this addon, the addon builds its own while the server runs: every player sees a one-line progress bar at the top of the screen, and when it is done everybody gets one
message in the chat (the new mesh is applied now; the performance will be better after the map is reloaded). The mesh is written to garrysmod/maps/<map>.nav so the next start of the map loads it.
%(nav_line)s

HOW TO INSTALL
- Install it like any addon (the Workshop, or a folder in garrysmod/addons). The order between addons does not matter for the mesh: the addon reads what the game really loaded.
- 64-bit branch of Garry's Mod only (a generation needs about 1 GB of memory on a big map).
- Nothing to configure. There is no menu. The settings are console variables (navmeshng_navboot*, navmeshng_navgen_*, navmeshng_navprep_*) and the commands (navmeshng_nav_prepare, navmeshng_nav_save, navmeshng_nav_restore,
  navmeshng_nav_backups) answer to the server console and to rcon only, not to a player, not even an admin of the game (in a listen server, the host).

THE LINE IN THE SERVER CONSOLE, A FEW SECONDS AFTER THE MAP STARTS
  [NavMeshNG] navmesh check: <verdict> (<keep or regenerate>): <reason>
  ours_shipped   the mesh the game loaded is the one this addon ships for the map: nothing to do.
  ours_saved     the mesh is one this addon wrote itself on this server earlier: nothing to do.
  none           the game found no mesh for the map: it is generated.
  foreign        the mesh is not ours (the map's own, the engine's, another addon's): it is replaced by a generated one (the file it replaces is backed up first, see below).
  stale_map      the map was updated since the shipped mesh was made: the shipped mesh is not trusted, a mesh is generated.
  If the line says the addon ships a mesh for the map and it is mounted but "another maps/<map>.nav comes first in the search path", a file maps/<map>.nav inside a folder of garrysmod/addons/
  hides ours: delete or rename that file, then restart the map.

WHERE THINGS GO
- The mesh: garrysmod/maps/<map>.nav. The file it replaces is first copied to garrysmod/data/navmeshng_navbackup/ (with its SHA-256, read back and compared before anything is written).
  To put it back: navmeshng_nav_backups lists them, navmeshng_nav_restore <name> confirm restores one (server console).
- The mesh cache of a generation: garrysmod/data/navmeshng_nav/.
- To NOT write to maps/ (a read-only server): navmeshng_navboot_save 0. To switch the whole flow off: navmeshng_navboot 0.

THE ADDON'S FILES (the release holds no menu, no window, no 3D comparison)
%(files)s
""" % {"name": name, "nav_line": nav_line, "files": "\n".join("  " + e for k in ("core", "shared", "client", "server") for e in lists[k])}


def human(n):
    return "%d B" % n if n < 1024 else ("%.1f KB" % (n / 1024) if n < 1048576 else "%.2f MB" % (n / 1048576))


def build(out, repo=REPO, navs=None, manifest=None, name="NavMeshNG", gmad=None):
    paths, notes, files, lists = release_files(repo)
    if os.path.isdir(out):
        shutil.rmtree(out)
    os.makedirs(out)
    sizes = []

    def put(dst_rel, data):
        dst = os.path.join(out, *dst_rel.split("/"))
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        with open(dst, "wb") as f:
            f.write(data)
        sizes.append((dst_rel, len(data)))

    for rel in paths:
        data = read(os.path.join(repo, *rel.split("/")))
        dst = rel[len("nav/"):]  # lua/x -> lua/x
        if rel == MANIFEST and manifest:
            data = read(manifest)
        put(dst, data)
    # the release list IS the list of the package: the autorun reads lua/navmeshng/files.lua
    put("lua/navmeshng/files.lua", read(os.path.join(repo, *LIST_FILE.split("/"))))
    sizes[:] = [(r, s) for r, s in sizes if r != "lua/navmeshng/files_release.lua"]
    nav_maps = []
    if navs:
        for f in sorted(os.listdir(navs)):
            if f.lower().endswith(".nav"):
                put("maps/" + f, read(os.path.join(navs, f)))
                nav_maps.append(f[:-4])
    put("addon.json", json.dumps({"title": name, "type": "servercontent", "tags": ["build"], "ignore": ["*.txt"]}, indent="\t").encode("utf8"))
    put("README.txt", readme(name, nav_maps, lists).encode("utf8"))
    if gmad:
        gma = out.rstrip("/\\") + ".gma"
        r = subprocess.run([gmad, "create", "-folder", out, "-out", gma], capture_output=True, text=True)
        if r.returncode != 0 or not os.path.isfile(gma):
            raise SystemExit("make_release: gmad failed: " + (r.stdout + r.stderr)[-400:])
        print("gma: %s (%s)" % (gma, human(os.path.getsize(gma))))
    return sizes, notes, nav_maps


def main(argv=None):
    ap = argparse.ArgumentParser(description="Build the folder of the public release of navmeshng, ready for gmad.")
    ap.add_argument("--out", required=True, help="the output folder (emptied first)")
    ap.add_argument("--navs", help="a folder of <map>.nav files to ship in maps/")
    ap.add_argument("--manifest", help="the manifest of the shipped meshes (default: the one of the repository)")
    ap.add_argument("--name", default="NavMeshNG", help="the title of the addon")
    ap.add_argument("--gmad", help="path of gmad.exe: also builds the .gma")
    ap.add_argument("--repo", default=REPO, help="the repository (default: this one)")
    a = ap.parse_args(argv)
    sizes, notes, nav_maps = build(os.path.abspath(a.out), os.path.abspath(a.repo), a.navs, a.manifest, a.name, a.gmad)
    for n in notes:
        print("note:", n)
    for rel, size in sorted(sizes, key=lambda t: (-t[1], t[0])):
        print("%12s  %s" % (human(size), rel))
    lua = sum(s for r, s in sizes if r.endswith(".lua"))
    navbytes = sum(s for r, s in sizes if r.endswith(".nav"))
    print("total: %s in %d files (lua %s, nav %s in %d meshes)" % (human(sum(s for _, s in sizes)), len(sizes), human(lua), human(navbytes), len(nav_maps)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
