"""List the files of Garry's Mod .gma archives (read-only), to find Workshop MAPS and the navmeshes they ship.

Usage:  python -I gma_list.py <folder-or-gma> [...] [--maps] [--json out.json]
  --maps   only print archives that contain maps/*.bsp, with their .nav/.ain entries.

GMA layout (public format, as gmad writes it): "GMAD", version byte, steamid u64, timestamp u64, [v>1: required-content
strings until an empty one], name, description (JSON), author (C strings), addon version i32, then entries
{u32 index (0 ends), C-string path, i64 size, u32 crc}, then the file data in order. Never writes anything.
"""
import json
import os
import struct
import sys


def cstr(f):
    out = bytearray()
    while True:
        b = f.read(1)
        if not b or b == b"\0":
            return out.decode("utf-8", "replace")
        out += b


def read_gma(path):
    with open(path, "rb") as f:
        if f.read(4) != b"GMAD":
            return None
        version = f.read(1)[0]
        f.read(16)  # steamid + timestamp
        if version > 1:
            while cstr(f):
                pass
        name = cstr(f)
        desc = cstr(f)
        cstr(f)  # author
        f.read(4)
        files = []
        while True:
            (idx,) = struct.unpack("<I", f.read(4))
            if idx == 0:
                break
            p = cstr(f)
            (size,) = struct.unpack("<q", f.read(8))
            f.read(4)
            files.append((p, size))
        return {"path": path, "name": name, "desc": desc[:200], "files": files}


def walk(args):
    for a in args:
        if os.path.isdir(a):
            for root, _dirs, names in os.walk(a):
                for n in names:
                    if n.lower().endswith((".gma", ".bin")):
                        yield os.path.join(root, n)
        else:
            yield a


def main():
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    argv = sys.argv[1:]
    only_maps = "--maps" in argv
    out_json = None
    if "--json" in argv:
        out_json = argv[argv.index("--json") + 1]
    paths = [a for a in argv if not a.startswith("--") and a != out_json]
    result = []
    for p in walk(paths):
        try:
            g = read_gma(p)
        except Exception as e:  # a legacy LZMA .bin or a broken file
            print("skip", p, e, file=sys.stderr)
            continue
        if not g:
            continue
        maps = [f for f, _ in g["files"] if f.lower().startswith("maps/") and f.lower().endswith(".bsp")]
        navs = [f for f, _ in g["files"] if f.lower().endswith(".nav")]
        ains = [f for f, _ in g["files"] if f.lower().endswith(".ain")]
        if only_maps and not maps:
            continue
        item = {"gma": p, "title": g["name"], "maps": maps, "navs": navs, "ains": ains, "nfiles": len(g["files"])}
        result.append(item)
        print("%s | %s | maps=%s | navs=%s | ains=%d" % (os.path.basename(os.path.dirname(p)), g["name"], maps, navs, len(ains)))
    if out_json:
        with open(out_json, "w", encoding="utf-8") as f:
            json.dump(result, f, indent=1)


if __name__ == "__main__":
    main()
