#!/usr/bin/env python3
"""merged_mount.py: build ONE folder that carries lua/ and lua/ of a worktree, to give to lua_mount / instances_launch {lua_mount} (stdlib, no game).

  python -I tools/merged_mount.py [--keep-old-autorun] <worktree> <out folder>

Why (NAVSEP1, 2026-12-13): the navmesh addon (navmeshng, folder nav/) loads itself through its own autorun, but a folder mounted with lua_mount only serves its lua/ folder: the lua/ of a
worktree is not on the Lua path, and the junction addons/navmeshng points to the MAIN tree (another version of the nav files). To test a worktree that changes the nav addon, mount the merged
copy: lua/ then lua/ over it (the two addons' files have different names except navmeshng/*), and the old autorun of the junction is neutralised (navmeshng_nav_init.lua). Run it again after an edit,
then lua_reload / map_load. The out folder is made again from nothing each time.
"""
import os
import shutil
import sys

STUB = "-- NAVSEP1: neutralised in a merged mount (the old autorun of the junction addons/navmeshng, replaced by autorun/navmeshng_init.lua)\n"


def build(worktree, out, stub=True):
    if os.path.exists(out):
        shutil.rmtree(out)
    lua = os.path.join(out, "lua")
    shutil.copytree(os.path.join(worktree, "lua"), lua)
    for extra in ("data_static", "materials", "models", "sound", "resource"):  # what the addon reads next to its Lua (the voice manifest...)
        src = os.path.join(worktree, extra)
        if os.path.isdir(src):
            shutil.copytree(src, os.path.join(out, extra))
    nav = os.path.join(worktree, "nav", "lua")
    if os.path.isdir(nav):
        shutil.copytree(nav, lua, dirs_exist_ok=True)
    if stub:
        auto = os.path.join(lua, "autorun")
        os.makedirs(auto, exist_ok=True)
        with open(os.path.join(auto, "navmeshng_nav_init.lua"), "w", encoding="utf8", newline="\n") as f:
            f.write(STUB)
    return out


def main(argv):
    keep = "--keep-old-autorun" in argv  # a tree from BEFORE NAVSEP1 (a baseline): its own navmeshng_nav_init.lua stays
    argv = [a for a in argv if a != "--keep-old-autorun"]

    if len(argv) != 2:
        print(__doc__)
        return 2
    out = build(os.path.abspath(argv[0]), os.path.abspath(argv[1]), stub=not keep)
    n = sum(len(fs) for _, _, fs in os.walk(out))
    print("merged_mount: %d files in %s" % (n, out))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
