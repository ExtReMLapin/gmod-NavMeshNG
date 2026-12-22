"""T09: build the .gma as the Workshop upload would (gmad create, with the ignore list of addon.json) and check what is inside. Uploads nothing.

Usage:  python -I tests/jobs/t09_client_gma.py --gmad "<GarrysMod>/bin/gmad.exe" --out <scratch>/navmeshng.gma [--folder <repository>]

Checks: gmad accepts the folder; every tracked file of lua/ is in the .gma with the same bytes; nothing else is (no tests, tools, docs, notes); every path is lower case (gmad lowers it, a Linux
server is case sensitive); every file named in lua/navmeshng/files.lua and in an include / Include / AddCSLuaFile is inside. Exit code 1 and one line per problem when something is wrong.
"""
import argparse
import os
import re
import struct
import subprocess
import sys


def cstr(b, at):
    end = b.index(b"\0", at)
    return b[at:end].decode("utf-8"), end + 1


def read_gma(path):
    b = open(path, "rb").read()
    if b[:4] != b"GMAD":
        raise SystemExit("not a .gma")
    version, at = b[4], 5 + 16
    if version > 1:
        while True:
            s, at = cstr(b, at)
            if not s:
                break
    for _ in range(3):  # name, description, author
        _, at = cstr(b, at)
    at += 4
    table = []
    while True:
        (n,) = struct.unpack_from("<I", b, at)
        at += 4
        if n == 0:
            break
        name, at = cstr(b, at)
        (size,) = struct.unpack_from("<q", b, at)
        at += 12
        table.append((name, size))
    out = {}
    for name, size in table:
        out[name] = b[at:at + size]
        at += size
    return out


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    ap = argparse.ArgumentParser()
    ap.add_argument("--gmad", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--folder", default=os.path.dirname(os.path.dirname(here)))
    a = ap.parse_args()
    folder = os.path.abspath(a.folder)
    if os.path.exists(a.out):
        os.remove(a.out)
    r = subprocess.run([a.gmad, "create", "-folder", folder, "-out", os.path.abspath(a.out)], capture_output=True, text=True, errors="replace")
    if r.returncode != 0 or not os.path.isfile(a.out):
        print(r.stdout[-1500:], r.stderr[-500:])
        raise SystemExit("gmad refused the folder")
    inside = read_gma(a.out)
    tracked = subprocess.run(["git", "-C", folder, "ls-files", "lua"], capture_output=True, text=True, check=True).stdout.split()
    bad = []
    for path in tracked:
        if path not in inside:
            bad.append("not in the .gma: " + path)
        elif inside[path] != open(os.path.join(folder, path), "rb").read():
            bad.append("other bytes in the .gma: " + path)
        if path != path.lower():
            bad.append("upper case in a path: " + path)
    for path in inside:
        if path not in tracked:
            bad.append("in the .gma and not a tracked file of lua/: " + path)
    named = set()
    for path, data in inside.items():
        text = re.sub(r"--[^\n]*", "", data.decode("utf-8"))
        named |= set(re.findall(r'(?:include|Include|AddCSLuaFile)\(\s*"([^"]+\.lua)"', text))
        if path == "lua/navmeshng/files.lua":
            named |= set(re.findall(r'"(navmeshng/[^"]+\.lua)"', text))
            named |= {"navmeshng/navgen/" + f for f in re.findall(r'=\s*"(sv_\w+\.lua)"', text)}
    if len(named) < 30:
        bad.append("only %d files named: the scan is broken" % len(named))
    bad += ["named by the code, not in the .gma: " + n for n in sorted(named) if "lua/" + n not in inside]
    print("%d files in the .gma (%d bytes), %d tracked in lua/, %d named by the code" % (len(inside), os.path.getsize(a.out), len(tracked), len(named)))
    for line in bad:
        print("PROBLEM " + line)
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
