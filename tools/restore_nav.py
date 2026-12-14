"""Put a navigation mesh file back BYTE FOR BYTE from the backups that `navmeshng_nav_save confirm` makes (NAVSAVE-1).

The addon's console command `navmeshng_nav_save confirm` copies garrysmod/maps/<map>.nav to garrysmod/data/navmeshng_navbackup/<map>_<YYYYMMDD-HHMMSS>.nav.dat before it writes, with a
manifest <map>_<YYYYMMDD-HHMMSS>.json (map, date, size, SHA256, origin). The in-game `navmeshng_nav_restore` can only REBUILD the mesh from the backup (Lua cannot write in maps/
except through navmesh.Save()): the result walks the same but is not the same bytes. This script copies the saved bytes back. Standard library only.

Usage (the folder is the game's `garrysmod` folder, or the folder that contains it; or set the environment variable GARRYSMOD_DIR):
  python -I tools/restore_nav.py --game "D:/SteamLibrary/steamapps/common/GarrysMod/garrysmod" list
  python -I tools/restore_nav.py --game ... restore <name>            shows what it would do, changes nothing
  python -I tools/restore_nav.py --game ... restore <name> --yes      does it
  python -I tools/restore_nav.py --game ... backup <map>              copies maps/<map>.nav to data/navmeshng_navbackup (same format as the addon's), changes nothing else
Options of `restore`:
  --yes      really do it (without it, the plan is printed and nothing changes)
  --remove   for a backup whose original came from an ADDON (origin "addon"): delete maps/<map>.nav instead of copying the bytes, so that the addon's own file is read again
  --force    for a save that CREATED the file: delete it even if it is no longer the file that was saved (someone saved again)

What it checks: the backup's size and SHA256 against its manifest (a damaged backup is refused and nothing is touched); the file it replaces is itself copied to
data/navmeshng_navbackup first (so a restore can be undone); the new file is written next to the old one then moved into place, and its SHA256 is read back.
A game that is running: the engine reads maps/<map>.nav only when the map loads and holds no lock on it, so the replacement works, but the game keeps its mesh in memory until the
next map load, and a later `navmeshng_nav_save confirm` would write over your restore. This script names the game processes it finds (Windows: tasklist) and still waits for --yes; it
CANNOT tell whether the running game has that very file open, so close the game or change map afterwards. Exit codes: 0 done (or plan printed), 1 refused, 2 bad usage.
"""
import argparse
import hashlib
import json
import os
import subprocess
import sys
import time

BACKUP_DIR = "navmeshng_navbackup"


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def running_games():
    """Names of the game processes found (Windows only; an empty list elsewhere or when tasklist fails)."""
    if os.name != "nt":
        return []
    try:
        out = subprocess.run(["tasklist", "/FO", "CSV", "/NH"], capture_output=True, text=True, timeout=20).stdout
    except Exception:
        return []
    found = set()
    for line in out.splitlines():
        name = line.split('","')[0].strip('"').lower()
        if name in ("gmod.exe", "hl2.exe", "srcds.exe", "srcds_win64.exe"):
            found.add(name)
    return sorted(found)


def game_dir(given):
    """The garrysmod folder: the given one, or the one it contains."""
    for cand in (given, os.path.join(given, "garrysmod")):
        if cand and os.path.isdir(os.path.join(cand, "maps")) and os.path.isdir(os.path.join(cand, "data")):
            return os.path.abspath(cand)
    return None


def backup_dir(game):
    return os.path.join(game, "data", BACKUP_DIR)


def read(path):
    with open(path, "rb") as f:
        return f.read()


def write_atomic(path, data):
    tmp = path + ".restore_tmp"
    with open(tmp, "wb") as f:
        f.write(data)
    os.replace(tmp, path)


def unique_base(game, map_name, stamp):
    base = "%s_%s" % (map_name, stamp)
    n = 1
    while os.path.exists(os.path.join(backup_dir(game), base + ".nav.dat")) or os.path.exists(os.path.join(backup_dir(game), base + ".json")):
        n += 1
        base = "%s_%s-%d" % (map_name, stamp, n)
    return base


def make_backup(game, map_name, data, origin, by):
    """Copy `data` (the bytes of maps/<map>.nav) to data/navmeshng_navbackup with a manifest like the addon's; read it back. Returns the name."""
    os.makedirs(backup_dir(game), exist_ok=True)
    now = time.time()
    stamp = time.strftime("%Y%m%d-%H%M%S", time.localtime(now))
    base = unique_base(game, map_name, stamp)
    dat = os.path.join(backup_dir(game), base + ".nav.dat")
    with open(dat, "wb") as f:
        f.write(data)
    if read(dat) != data:
        os.remove(dat)
        raise RuntimeError("the backup copy does not match the original")
    manifest = {"format": 1, "kind": "replaced", "map": map_name, "date": time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(now)), "stamp": stamp, "name": base,
                "by": by, "origin": origin, "size": len(data), "sha256": sha256(data), "backup": BACKUP_DIR + "/" + base + ".nav.dat"}
    with open(os.path.join(backup_dir(game), base + ".json"), "w") as f:
        json.dump(manifest, f, indent="\t")
    return base


def load_manifests(game):
    out = []
    d = backup_dir(game)
    if not os.path.isdir(d):
        return out
    for f in sorted(os.listdir(d)):
        if f.endswith(".json"):
            try:
                with open(os.path.join(d, f)) as fh:
                    m = json.load(fh)
            except (OSError, ValueError):
                continue
            if isinstance(m, dict) and m.get("map"):
                m.setdefault("name", f[:-5])
                out.append(m)
    out.sort(key=lambda m: str(m.get("stamp", "")), reverse=True)
    return out


def base_of(name):
    name = os.path.basename(name.replace("\\", "/"))
    for ext in (".nav.dat", ".json"):
        if name.endswith(ext):
            name = name[: -len(ext)]
    return name


def cmd_list(game, args, say):
    ms = load_manifests(game)
    if not ms:
        say("No navigation backup in %s." % backup_dir(game))
        return 0
    say("Navigation backups (%s), newest first:" % backup_dir(game))
    for m in ms:
        if m.get("kind") == "created":
            say("- %s: %s, created the file (no original to keep)" % (m["name"], m.get("date")))
        else:
            say("- %s: %s, %s, %s bytes, sha256 %s..., origin %s" % (m["name"], m.get("date"), m["map"], m.get("size"), str(m.get("sha256"))[:12], m.get("origin")))
    return 0


def cmd_backup(game, args, say):
    path = os.path.join(game, "maps", args.map + ".nav")
    if not os.path.isfile(path):
        say("refused: %s does not exist (nothing to back up)" % path)
        return 1
    name = make_backup(game, args.map, read(path), "game folder", "backup_nav.py")
    say("backed up %s as data/%s/%s.nav.dat (manifest %s.json)" % (path, BACKUP_DIR, name, name))
    return 0


def cmd_restore(game, args, say, running):
    base = base_of(args.name)
    manifest = next((m for m in load_manifests(game) if m["name"] == base), None)
    if manifest is None:
        say("refused: no backup named %s (the names: list)" % base)
        return 1
    map_name = manifest["map"]
    nav = os.path.join(game, "maps", map_name + ".nav")
    games = running()
    if games:
        say("WARNING: a game is running (%s). The engine reads maps/%s.nav at the next map load only; this script cannot tell whether that file is open in it." % (", ".join(games), map_name))
    dry = not args.yes

    if manifest.get("kind") == "created":
        saved = manifest.get("saved") or {}
        if not os.path.isfile(nav):
            say("nothing to undo: %s is already gone" % nav)
            return 0
        if sha256(read(nav)) != saved.get("sha256") and not args.force:
            say("refused: %s is no longer the file that was saved (SHA256 differs: it was saved again or changed). --force deletes it anyway." % nav)
            return 1
        if dry:
            say("would delete %s (the file %s created; there was no original). Add --yes to do it." % (nav, base))
            return 0
        os.remove(nav)
        say("deleted %s" % nav)
        return 0

    bpath = os.path.join(game, "data", *manifest["backup"].split("/")) if manifest.get("backup") else None
    if not bpath or not os.path.isfile(bpath):
        bpath = os.path.join(backup_dir(game), base + ".nav.dat")
    if not os.path.isfile(bpath):
        say("refused: the backup file %s is missing" % bpath)
        return 1
    data = read(bpath)
    if len(data) != manifest.get("size") or sha256(data) != manifest.get("sha256"):
        say("refused: %s does not match its manifest (size or SHA256): it was changed or damaged. Nothing was touched." % bpath)
        return 1

    if args.remove and manifest.get("origin") != "addon":
        say("refused: --remove is for a backup whose original came from an addon (this one: %s); for a game-folder original the bytes must be copied back" % manifest.get("origin"))
        return 1

    current = read(nav) if os.path.isfile(nav) else None
    if args.remove:
        if current is None:
            say("nothing to remove: %s does not exist" % nav)
            return 0
        action = "delete %s so that the addon's own file is read again" % nav
    else:
        if current is not None and current == data:
            say("already identical: %s is the backed up file (SHA256 %s...). Nothing changed." % (nav, manifest["sha256"][:12]))
            return 0
        action = "copy %d bytes of %s back to %s (SHA256 %s...)" % (len(data), os.path.basename(bpath), nav, manifest["sha256"][:12])

    if dry:
        say("would " + action + (", after keeping a copy of the file it replaces in data/%s" % BACKUP_DIR if current is not None else "") + ". Add --yes to do it.")
        return 0

    if current is not None:
        kept = make_backup(game, map_name, current, "game folder", "restore_nav.py")
        say("the file being replaced is kept as data/%s/%s.nav.dat" % (BACKUP_DIR, kept))
    if args.remove:
        os.remove(nav)
        say("deleted %s" % nav)
        return 0
    write_atomic(nav, data)
    if sha256(read(nav)) != manifest["sha256"]:
        say("ERROR: the file written does not match the backup. Check the disk.")
        return 1
    say("restored %s byte for byte (%d bytes, SHA256 %s)." % (nav, len(data), manifest["sha256"]))
    return 0


def main(argv=None, running=running_games, say=print):
    p = argparse.ArgumentParser(description="Restore or back up garrysmod/maps/<map>.nav (see the top of this file).")
    p.add_argument("--game", default=os.environ.get("GARRYSMOD_DIR"), help="the garrysmod folder, or the folder that contains it (default: $GARRYSMOD_DIR)")
    sub = p.add_subparsers(dest="cmd")
    sub.add_parser("list")
    b = sub.add_parser("backup")
    b.add_argument("map")
    r = sub.add_parser("restore")
    r.add_argument("name")
    r.add_argument("--yes", action="store_true")
    r.add_argument("--remove", action="store_true")
    r.add_argument("--force", action="store_true")
    try:
        args = p.parse_args(argv)
    except SystemExit as e:
        return 2 if e.code else 0
    if not args.cmd:
        p.print_usage()
        return 2
    if not args.game:
        say("usage error: give --game <garrysmod folder> (or set GARRYSMOD_DIR)")
        return 2
    game = game_dir(args.game)
    if not game:
        say("usage error: %s is not a garrysmod folder (no maps/ and data/ inside, here or in garrysmod/)" % args.game)
        return 2
    if args.cmd == "list":
        return cmd_list(game, args, say)
    if args.cmd == "backup":
        return cmd_backup(game, args, say)
    return cmd_restore(game, args, say, running)


if __name__ == "__main__":
    sys.exit(main())
