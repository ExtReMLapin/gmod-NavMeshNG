#!/usr/bin/env python3
"""farm.py: the OVERNIGHT FARM of the navmesh addon (NAVFARM1). Stdlib only, run with `python -I`.

Unattended, it takes a list of maps and, for each one, produces a real `<map>.nav` made by our generator (RELEASE options) plus one manifest entry, one map at a time per server,
several servers at once. Output: <out>/maps/<map>.nav, <out>/manifest.lua, <out>/farm_ledger.json (resumable), <out>/report_<date>.md. Nothing is written to the owner's game folder.

  python -I tools/farm.py list  [--count 100] [--sort totaluniquesubscribers]        the Workshop's most subscribed maps -> farm_data/maps_<date>.json
  python -I tools/farm.py run   --source local:<folder> [--maps a,b] [--workers 2]   maps that are plain .bsp files in a folder (no Workshop, no download)
  python -I tools/farm.py run   --source workshop --list farm_data/maps_<date>.json   Workshop maps: ONE sequential steamcmd downloader outside the game
  python -I tools/farm.py report [--out farm_out]                                    the markdown table from the ledger
  python -I tools/farm.py prefilter <file.bsp>                                       the offline pre-filter alone (header, entity / static-prop / pak models)
  python -I tools/farm.py bridge-tools                                               the real tool names and schemas of the MCP bridge

Roles (owner's rules, 2026-12-13): (1) the Workshop is touched by ONE thread, here, outside the game (steamcmd anonymous), at most --prefetch finished downloads ahead of the workers; a small pool
(--unzip-threads) extracts each .gma (fastgmad, then the game's gmad.exe, then a pure-Python GMAD reader) and does everything that needs no game (BSP check, map hash, error-model pre-filter, planned
resource merge), so a worker that finishes a map takes the next READY one at once; the servers only ever see a plain .bsp copied under THEIR OWN unique file name farm<worker>_<map>.bsp; (2) N srcds workers, one map at a time each, memory-bound count; (3) servers are started through the MCP
bridge (`gmod-mcp-bridge`, a stdio JSON-RPC process) in benchmark mode with `lua_mount` of a merged addon folder, and ONLY the farm's own servers are closed, by pid; (4) the .nav of
a map is saved by the existing writer on the farm's unique name and collected here; the reference .nav files of the server folder are hashed before and after.
Files (NAVFARM2): the download folder, the queue and the output default to a `farm_work` folder on the fixed disk with the most free space (--work-dir to choose). Console (tools/farm_ui.py): one
tqdm bar per worker and a global "navmeshed" bar, or plain lines with `##progress` lines (--bars, --no-bars).
"""
import argparse
import contextlib
import ctypes
import datetime
import glob
import hashlib
import itertools
import json
import lzma
import os
import queue
import re
import shutil
import struct
import subprocess
import sys
import threading
import time
import traceback
import urllib.parse
import urllib.request
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))

if HERE not in sys.path:  # `python -I` leaves the script's folder out of sys.path
    sys.path.insert(0, HERE)

import farm_ui  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(HERE))
DEFAULT_SERVER_DIR = r"D:\gmod-srcds\server"
DEFAULT_STEAMCMD = r"D:\gmod-srcds\steamcmd\steamcmd.exe"
DEFAULT_FASTGMAD = r"D:\gmod-srcds\fastgmad\fastgmad.exe"  # WilliamVenner/fastgmad v0.2.1 (Rust): the default extractor,
DEFAULT_GMAD = r"D:\SteamLibrary\steamapps\common\GarrysMod\bin\gmad.exe"  # the addon creator that ships with Garry's Mod (owner, 2026-12-13)
REFERENCE_NAVS = {
    "gm_construct.nav": "e839c5ef26dfaaa852d8c23b7b434515f975021aa36be9f7371bda70f08f76b8",
    "gm_flatgrass.nav": "545d8873b5444b5cba378a063274b4e1089653ccb3f5bb4eb672e91aea8166a4",
}
RELEASE_OPTIONS = ["navmeshng_navgen_decomp", "navmeshng_navgen_hiding_spots", "navmeshng_navgen_water", "navmeshng_navgen_skybox", "navmeshng_navgen_crouch", "navmeshng_navgen_headroom"]
CRASH_CODES = ("client_crashed", "server_crashed", "instance_hung", "peer_unhealthy", "realm_reset", "bridge_dead")
TRANSIENT_CODES = ("coordinator_changing", "map_load_in_progress", "launch_in_progress", "port_conflict", "low_memory")  # refused BEFORE anything ran: always safe to retry
IDEMPOTENT = ("lua_job_status", "status", "errors_since", "instances_list", "lua_job_cancel", "instances_close")  # asking again after relay_lost changes nothing


LOG_SINK = [None]  # the console (farm_ui) takes over the farm's own lines while bars are drawn: a plain print would tear them


def log(*a):
    line = " ".join([time.strftime("%H:%M:%S")] + [str(x) for x in a])

    if LOG_SINK[0]:
        LOG_SINK[0](line)
    else:
        print(line, flush=True)


def iso(t=None):
    return datetime.datetime.fromtimestamp(t if t else time.time()).strftime("%Y-%m-%d %H:%M:%S")


def atomic_write(path, data):
    """Write a file so that a reader never sees half of it (temp file in the same folder, then os.replace; retried: Windows refuses while another process holds it)."""
    d = os.path.dirname(os.path.abspath(path))
    os.makedirs(d, exist_ok=True)
    tmp = "%s.tmp%d_%d" % (path, os.getpid(), threading.get_ident())
    mode = "wb" if isinstance(data, (bytes, bytearray)) else "w"
    with open(tmp, mode, **({} if mode == "wb" else {"encoding": "utf-8", "newline": "\n"})) as f:
        f.write(data)
        f.flush()
        os.fsync(f.fileno())
    for k in range(20):
        try:
            os.replace(tmp, path)
            return
        except PermissionError:
            time.sleep(0.1 * (k + 1))
    os.replace(tmp, path)


def sha256_file(path, chunk=1 << 20):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            b = f.read(chunk)
            if not b:
                return h.hexdigest()
            h.update(b)


def safe_name(s, n=40):
    return re.sub(r"[^a-z0-9_]+", "_", str(s).lower()).strip("_")[:n] or "map"


def remove_quiet(path):
    """Delete a file or a folder; False when it is still held (a server that has not let go yet): the caller retries later."""
    try:
        if os.path.isdir(path):
            shutil.rmtree(path)
        elif os.path.exists(path):
            os.remove(path)
        return True
    except OSError:
        return False


# ----------------------------------------------------------------------------------------------------------------------------------------------------
# The machine (injectable: the tests replace it)


class RealSys:
    """Memory, processes, disk. Windows through ctypes (no psutil)."""

    def free_ram_mb(self):
        if os.name != "nt":
            try:
                for line in open("/proc/meminfo"):
                    if line.startswith("MemAvailable"):
                        return int(line.split()[1]) // 1024
            except OSError:
                pass
            return 1 << 30

        class MS(ctypes.Structure):
            _fields_ = [("dwLength", ctypes.c_ulong), ("dwMemoryLoad", ctypes.c_ulong), ("ullTotalPhys", ctypes.c_ulonglong), ("ullAvailPhys", ctypes.c_ulonglong),
                        ("ullTotalPageFile", ctypes.c_ulonglong), ("ullAvailPageFile", ctypes.c_ulonglong), ("ullTotalVirtual", ctypes.c_ulonglong),
                        ("ullAvailVirtual", ctypes.c_ulonglong), ("ullAvailExtendedVirtual", ctypes.c_ulonglong)]

        m = MS()
        m.dwLength = ctypes.sizeof(MS)
        ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(m))
        return int(m.ullAvailPhys // (1024 * 1024))

    def proc_mem_mb(self, pid):
        """Private bytes of a process in MB (what a server really holds), None when unknown."""
        if os.name != "nt":
            return None

        class PMC(ctypes.Structure):
            _fields_ = [("cb", ctypes.c_ulong), ("PageFaultCount", ctypes.c_ulong), ("PeakWorkingSetSize", ctypes.c_size_t), ("WorkingSetSize", ctypes.c_size_t),
                        ("QuotaPeakPagedPoolUsage", ctypes.c_size_t), ("QuotaPagedPoolUsage", ctypes.c_size_t), ("QuotaPeakNonPagedPoolUsage", ctypes.c_size_t),
                        ("QuotaNonPagedPoolUsage", ctypes.c_size_t), ("PagefileUsage", ctypes.c_size_t), ("PeakPagefileUsage", ctypes.c_size_t), ("PrivateUsage", ctypes.c_size_t)]

        k32 = ctypes.windll.kernel32
        k32.OpenProcess.restype = ctypes.c_void_p
        h = k32.OpenProcess(0x1000 | 0x0400, False, int(pid))

        if not h:
            return None

        try:
            c = PMC()
            c.cb = ctypes.sizeof(PMC)
            ok = ctypes.windll.psapi.GetProcessMemoryInfo(ctypes.c_void_p(h), ctypes.byref(c), c.cb)

            return int(c.PrivateUsage // (1024 * 1024)) if ok else None
        finally:
            k32.CloseHandle(ctypes.c_void_p(h))

    def pid_alive(self, pid):
        if os.name != "nt":
            try:
                os.kill(pid, 0)

                return True
            except OSError:
                return False

        k32 = ctypes.windll.kernel32
        k32.OpenProcess.restype = ctypes.c_void_p
        h = k32.OpenProcess(0x1000, False, int(pid))

        if not h:
            return False

        try:
            code = ctypes.c_ulong()
            k32.GetExitCodeProcess(ctypes.c_void_p(h), ctypes.byref(code))

            return code.value == 259
        finally:
            k32.CloseHandle(ctypes.c_void_p(h))

    def kill(self, pid):
        """Kill ONE process by its pid (never by name: other agents' servers have the same name)."""
        if os.name == "nt":
            subprocess.run(["taskkill", "/PID", str(int(pid)), "/F"], capture_output=True)
        else:
            try:
                os.kill(int(pid), 9)
            except OSError:
                pass

    def disk_free_gb(self, path):
        os.makedirs(path, exist_ok=True)

        return shutil.disk_usage(path).free / 1e9

    def fixed_disks(self):
        """The machine's fixed disks, [{root, free_gb, total_gb}] (NAVFARM2). Windows: the logical drives of type DRIVE_FIXED (a USB stick, a network share and a CD are not candidates);
        elsewhere the disk of the repository."""
        roots = []

        if os.name == "nt":
            mask = ctypes.windll.kernel32.GetLogicalDrives()

            for i in range(26):
                if mask & (1 << i):
                    root = "%s:\\" % chr(65 + i)

                    if ctypes.windll.kernel32.GetDriveTypeW(ctypes.c_wchar_p(root)) == 3:
                        roots.append(root)
        else:
            roots.append(os.path.abspath(os.sep))

        out = []

        for r in roots:
            try:
                u = shutil.disk_usage(r)
            except OSError:  # a drive with no medium or no right
                continue

            out.append({"root": r, "free_gb": u.free / 1e9, "total_gb": u.total / 1e9})

        return out


# ----------------------------------------------------------------------------------------------------------------------------------------------------
# Where the files live (NAVFARM2, owner 2026-12-13: the disk with the most free space)

WORK_SUBDIR = "farm_work"


def _norm_path(x):
    return os.path.normcase(os.path.abspath(x)).replace("\\", "/").rstrip("/")


def disk_for(path, disks):
    """The disk (an entry of `disks`) that holds `path`: the one whose root is the longest prefix of it. None when none matches."""
    p = _norm_path(path)
    best, best_len = None, -1

    for d in disks:
        root = _norm_path(d["root"])

        if (p == root or p.startswith(root + "/")) and len(root) > best_len:
            best, best_len = d, len(root)

    return best


def pick_work_dir(sys_, explicit=None, min_free_gb=10, fallback=None, exists=os.path.exists):
    """The folder for the steamcmd download folder, the extraction queue and the farm's output. `explicit` (--work-dir) wins. Otherwise a `farm_work` folder on the fixed disk with the most
    free space (shutil.disk_usage over the fixed drives); a disk that already holds the ledger of an earlier run (`farm_work/farm_out/farm_ledger.json`) and still has `min_free_gb` free is
    kept, so that a resumed run finds its ledger. Returns {path, root, free_gb, why, disks}."""
    disks = sorted(sys_.fixed_disks(), key=lambda d: -d["free_gb"])
    table = ", ".join("%s %.1f GB free" % (d["root"].rstrip("\\/"), d["free_gb"]) for d in disks) or "no fixed disk seen"

    if explicit:
        d = disk_for(explicit, disks)

        return {"path": explicit, "root": d["root"] if d else None, "free_gb": d["free_gb"] if d else None, "disks": disks,
                "why": "--work-dir given (%s); fixed disks: %s" % (explicit, table)}

    if not disks:
        base = fallback or ROOT

        return {"path": os.path.join(base, WORK_SUBDIR), "root": None, "free_gb": None, "disks": disks, "why": "no fixed disk could be read: the repository's own folder (%s)" % base}

    best = disks[0]

    for d in disks:
        if d["free_gb"] >= min_free_gb and exists(os.path.join(d["root"], WORK_SUBDIR, "farm_out", "farm_ledger.json")):
            why = "%s holds the ledger of an earlier run (resuming there; %.1f GB free, the biggest is %s with %.1f GB); fixed disks: %s" % (
                d["root"].rstrip("\\/"), d["free_gb"], best["root"].rstrip("\\/"), best["free_gb"], table)

            return {"path": os.path.join(d["root"], WORK_SUBDIR), "root": d["root"], "free_gb": d["free_gb"], "why": why, "disks": disks}

    second = disks[1] if len(disks) > 1 else None
    why = "%s has the most free space (%.1f GB%s); fixed disks: %s" % (best["root"].rstrip("\\/"), best["free_gb"], (", next %s %.1f GB" % (second["root"].rstrip("\\/"), second["free_gb"])) if second else "", table)

    return {"path": os.path.join(best["root"], WORK_SUBDIR), "root": best["root"], "free_gb": best["free_gb"], "why": why, "disks": disks}


def server_disk_warning(sys_, server_dir):
    """A warning text (never an error) when the srcds folder is not on the fixed disk with the most free space, with the numbers; None when it is, or when its disk cannot be seen."""
    disks = sorted(sys_.fixed_disks(), key=lambda d: -d["free_gb"])
    mine = disk_for(server_dir, disks)

    if not disks or mine is None or mine is disks[0] or mine["free_gb"] >= disks[0]["free_gb"]:
        return None

    return ("srcds (%s) is on %s with %.1f GB free, but %s has %.1f GB free: move the server folder there (--server-dir) when the maps' resources may fill %s" % (
        server_dir, mine["root"].rstrip("\\/"), mine["free_gb"], disks[0]["root"].rstrip("\\/"), disks[0]["free_gb"], mine["root"].rstrip("\\/")))


def resolve_paths(a, sys_=None):
    """Fills --out and --data from the work folder when they were not given (idempotent). Sets a.work_choice (what pick_work_dir returned, or None when both were given)."""
    if getattr(a, "out", None) and getattr(a, "data", None):
        a.work_choice = getattr(a, "work_choice", None)

        return a

    sys_ = sys_ or RealSys()
    choice = pick_work_dir(sys_, a.work_dir, getattr(a, "min_free_gb", 10))
    a.work_choice = choice
    a.out = a.out or os.path.join(choice["path"], "farm_out")
    a.data = a.data or os.path.join(choice["path"], "farm_data")

    return a


# ----------------------------------------------------------------------------------------------------------------------------------------------------
# The ledger


class Ledger:
    """farm_ledger.json: one record per map, written atomically after every change. status: pending | fetched | running | done | skipped | failed.
    done and skipped are final (a restart skips them); failed is tried again by a later run until `attempts` reaches max_attempts; running / fetched at start = a run that died."""

    FINAL = ("done", "skipped")

    def __init__(self, path):
        self.path = path
        self.lock = threading.RLock()
        self.on_final = None  # called (no lock held) when a record reaches done, skipped or failed: the console counts it
        self.data = {"version": 1, "created": iso(), "maps": {}}

        if os.path.exists(path):
            with open(path, encoding="utf-8") as f:
                self.data = json.load(f)

            self.data.setdefault("maps", {})

    def save(self):
        self.data["saved"] = iso()
        atomic_write(self.path, json.dumps(self.data, indent=1, sort_keys=False))

    def get(self, mid):
        with self.lock:
            return json.loads(json.dumps(self.data["maps"].get(str(mid), {})))

    def update(self, mid, **kw):
        with self.lock:
            rec = self.data["maps"].setdefault(str(mid), {"id": str(mid), "status": "pending", "attempts": 0, "first_seen": iso()})
            before = rec.get("status")
            rec.update(kw)
            rec["updated"] = iso()
            self.save()
            fire = self.on_final and rec.get("status") in ("done", "skipped", "failed") and before != rec.get("status")

        if fire:
            try:
                self.on_final(str(mid), rec["status"])
            except Exception:  # a console problem never stops the farm
                pass

        return rec

    def counts(self, ids=None):
        """{shipped, not_shipped, skipped, failed} over `ids` (default every record): the numbers of the console's global bar."""
        with self.lock:
            out = {"shipped": 0, "not_shipped": 0, "skipped": 0, "failed": 0}

            for mid, r in self.data["maps"].items():
                if ids is not None and mid not in ids:
                    continue

                st = r.get("status")

                if st == "done":
                    out["not_shipped" if r.get("not_shipped") else "shipped"] += 1
                elif st in ("skipped", "failed"):
                    out[st] += 1

            return out

    def status(self, mid):
        return self.get(mid).get("status")

    def should_run(self, mid, max_attempts):
        rec = self.get(mid)
        st = rec.get("status")

        if st in self.FINAL:
            return False

        if st == "failed" and rec.get("attempts", 0) >= max_attempts:
            return False

        return True

    def recover_interrupted(self):
        """A run that died (power, Ctrl-C, crash of the script) leaves records at fetched / running: they go back to pending, the attempt counts."""
        with self.lock:
            n = 0

            for rec in self.data["maps"].values():
                if rec.get("status") in ("running", "fetched", "fetching"):
                    rec["status"] = "pending"
                    rec["note"] = "interrupted by a run that did not finish (was %s)" % rec.get("status")
                    n += 1

            if n:
                self.save()

            return n

    def all(self):
        with self.lock:
            return [json.loads(json.dumps(r)) for r in self.data["maps"].values()]


# ----------------------------------------------------------------------------------------------------------------------------------------------------
# GMAD (Garry's Mod addon archive) reader, pure Python


class GmaError(Exception):
    pass


def _cstr(f):
    out = bytearray()

    while True:
        b = f.read(1)

        if not b:
            raise GmaError("truncated string")

        if b == b"\0":
            return out.decode("utf-8", "replace")

        out += b


class Gma:
    """GMAD v1..v3: "GMAD", version u8, steamid u64, timestamp u64, [v>1: required content strings until an empty one], name, description, author (C strings), addon version i32,
    then entries {u32 index (0 ends), C string path, i64 size, u32 crc}, then the file bodies in the same order, then a u32 crc of the whole file."""

    def __init__(self, path):
        self.path = path
        self.files = []
        self.required = []

        with open(path, "rb") as f:
            if f.read(4) != b"GMAD":
                raise GmaError("not a GMAD file")

            self.version = f.read(1)[0]
            f.read(16)

            if self.version > 1:
                while True:
                    s = _cstr(f)

                    if not s:
                        break

                    self.required.append(s)

            self.name = _cstr(f)
            self.description = _cstr(f)
            self.author = _cstr(f)
            f.read(4)
            table = []

            while True:
                idx = struct.unpack("<I", f.read(4))[0]

                if idx == 0:
                    break

                p = _cstr(f)
                size, crc = struct.unpack("<qI", f.read(12))
                table.append([p.replace("\\", "/"), size, crc])

            off = f.tell()

            for p, size, crc in table:
                self.files.append({"path": p, "size": size, "crc": crc, "offset": off})
                off += size

    def find(self, pattern):
        rx = re.compile(pattern, re.I)

        return [e for e in self.files if rx.search(e["path"])]

    def extract(self, entry, dest):
        """Stream one entry to `dest` (atomic: a .part file renamed at the end). Returns True when the crc32 of the file table matches."""
        import zlib

        part = dest + ".part"
        os.makedirs(os.path.dirname(os.path.abspath(dest)), exist_ok=True)
        crc = 0

        try:
            with open(self.path, "rb") as f, open(part, "wb") as o:
                f.seek(entry["offset"])
                left = entry["size"]

                while left > 0:
                    b = f.read(min(1 << 20, left))

                    if not b:
                        raise GmaError("truncated body of " + entry["path"])

                    crc = zlib.crc32(b, crc)
                    o.write(b)
                    left -= len(b)

        except BaseException:
            remove_quiet(part)
            raise

        os.replace(part, dest)

        # some tools write a wrong crc in the file table (measured: PBA Light's pba_demo.bsp): a mismatch is reported, not fatal; the BSP's own header and lumps are checked afterwards
        return (crc & 0xFFFFFFFF) == entry["crc"]


def safe_rel(path):
    """The relative path of an addon entry with forward slashes, or None when it is absolute, climbs out (`..`), has a drive letter or is empty."""
    p = str(path).replace("\\", "/").strip("/")
    parts = [x for x in p.split("/") if x not in ("", ".")]

    if not parts or ".." in parts or ":" in p or str(path).startswith(("/", "\\")):
        return None

    return "/".join(parts)


# what a map addon may NOT bring into a farm server by default: Lua (a Workshop map's autorun must not run there), the gamemodes, configs (cfg/<map>.cfg runs at map load), binaries,
# the addon's own description file. `--allow-map-lua` lifts the first two kinds.
MERGE_EXCLUDED_DIRS = ("lua", "gamemodes", "cfg")
MERGE_EXCLUDED_EXT = (".dll", ".exe", ".bat", ".cmd", ".ps1", ".so", ".dylib", ".vbs", ".js")
MERGE_EXCLUDED_NAMES = ("addon.json",)


def plan_merge(tree, allow_lua=False):
    """The merge of an extracted map addon into the server's garrysmod folder, PLANNED (NAVFARM2: this runs in the pre-unzip stage, no game and no server needed): what would be copied
    (`files`: {rel, full, size}), what is left out (MERGE_EXCLUDED_*; lua/ and gamemodes/ and .lua files come back with allow_lua), the map's own .nav files with their sha256 (`nav`), and the
    unsafe paths (absolute or climbing out of the folder). maps/*.bsp is never merged (the farm copies it under its own name). Returns {files, bytes, excluded, nav, unsafe}."""
    out = {"files": [], "bytes": 0, "excluded": {}, "nav": [], "unsafe": 0}
    excl = out["excluded"]

    def skip(kind):
        excl[kind] = excl.get(kind, 0) + 1

    for root, _dirs, fs in os.walk(tree):
        for f in sorted(fs):
            full = os.path.join(root, f)
            rel = safe_rel(os.path.relpath(full, tree))

            if rel is None:
                out["unsafe"] += 1

                continue

            low = rel.lower()
            top = low.split("/", 1)[0]

            if low.startswith("maps/") and low.count("/") == 1 and low.endswith(".bsp"):
                continue

            if low.startswith("maps/") and low.count("/") == 1 and low.endswith(".nav"):
                out["nav"].append({"file": rel, "bytes": os.path.getsize(full), "sha256": sha256_file(full), "full": full})

                continue

            if low in MERGE_EXCLUDED_NAMES:
                skip("addon.json")

                continue

            if not allow_lua and (top in ("lua", "gamemodes") or low.endswith(".lua")):
                skip("lua")

                continue

            if top == "cfg":
                skip("cfg")

                continue

            if low.endswith(MERGE_EXCLUDED_EXT):
                skip("binary")

                continue

            size = os.path.getsize(full)
            out["files"].append({"rel": rel, "full": full, "size": size})
            out["bytes"] += size

    return out


_PLACE_FALLBACK_LOCK = threading.Lock()


def place_file(src, dst, size=None, overwrite=False):
    """Copy `src` to `dst` so that no other worker ever sees half of it and never over a file that is there (NAVFARM2, several workers merge into the one server folder at once): the copy
    goes to a temporary name of its own (pid and thread), then a HARD LINK to the final name, which fails when the name is taken (atomic 'create only if absent', also on NTFS); the
    temporary name is removed. A file that exists with the same size is `same`, with another size a `conflict` (kept). A file system without hard links falls back to a lock plus a rename.
    Returns 'added' | 'same' | 'conflict' | 'replaced'."""
    size = os.path.getsize(src) if size is None else size

    def classify():
        if os.path.getsize(dst) == size:
            return "same"

        return None if overwrite else "conflict"

    if os.path.exists(dst):
        k = classify()

        if k:
            return k

    os.makedirs(os.path.dirname(dst), exist_ok=True)
    tmp = "%s.farmpart%d_%d" % (dst, os.getpid(), threading.get_ident())
    shutil.copyfile(src, tmp)

    try:
        if overwrite and os.path.exists(dst):
            os.replace(tmp, dst)

            return "replaced"

        try:
            os.link(tmp, dst)

            return "added"
        except FileExistsError:
            return classify() or "conflict"
        except OSError:  # no hard links on this file system
            with _PLACE_FALLBACK_LOCK:
                if os.path.exists(dst):
                    return classify() or "conflict"

                os.replace(tmp, dst)

                return "added"
    finally:
        try:
            os.remove(tmp)
        except OSError:
            pass


def apply_merge(plan, gm_dir, nav_dir=None, overwrite=False):
    """Do a plan_merge plan: copy each file with place_file (no lock between workers needed), put the map's own .nav aside in `nav_dir` (never merged: it would shadow our generation).
    Returns {added: [rel...], conflicts: [rel...], replaced, same, excluded, nav: [{file, bytes, sha256, aside}], unsafe, bytes}."""
    out = {"added": [], "conflicts": [], "replaced": [], "same": 0, "excluded": dict(plan["excluded"]), "nav": [], "unsafe": plan["unsafe"], "bytes": 0}

    for n in plan["nav"]:
        nav = {k: n[k] for k in ("file", "bytes", "sha256")}

        if nav_dir:
            os.makedirs(nav_dir, exist_ok=True)
            nav["aside"] = os.path.join(nav_dir, nav["sha256"][:12] + "_" + os.path.basename(n["file"]))
            shutil.copyfile(n["full"], nav["aside"])

        out["nav"].append(nav)

    for f in plan["files"]:
        k = place_file(f["full"], os.path.join(gm_dir, *f["rel"].split("/")), f["size"], overwrite)

        if k == "same":
            out["same"] += 1
        elif k == "conflict":
            out["conflicts"].append(f["rel"])
        else:
            if k == "replaced":
                out["replaced"].append(f["rel"])

            out["added"].append(f["rel"])
            out["bytes"] += f["size"]

    return out


def merge_resources(tree, gm_dir, nav_dir=None, allow_lua=False, overwrite=False, lock=None, listing=None):
    """Merge the files of an extracted map addon (`tree`) into the server's garrysmod folder (`gm_dir`) WITHOUT overwriting a file that is there: models, materials, sound, particles,
    resource... everything but the exclusions (see plan_merge). A file that exists with another size is a CONFLICT (kept, listed), with the same size it counts as `same`; `overwrite`
    replaces conflicts. maps/*.nav is copied aside into `nav_dir` and described. `lock` and `listing` are kept for old callers and unused: place_file is safe between threads.
    Returns {added, conflicts, replaced, same, excluded, nav, unsafe, bytes}."""
    return apply_merge(plan_merge(tree, allow_lua), gm_dir, nav_dir, overwrite)


def find_tool(flag, env):
    """An extractor program: the flag's file if it exists, else the environment variable's file, else None."""
    for cand in (flag, os.environ.get(env)):
        if cand and os.path.isfile(cand):
            return cand

    return None


def find_gmad(flag=None):
    """gmad.exe of Garry's Mod: the --gmad flag if that file exists, else the GMAD_EXE environment variable, else None."""
    return find_tool(flag, "GMAD_EXE")


def find_fastgmad(flag=None):
    """fastgmad.exe (Rust, https://github.com/WilliamVenner/fastgmad): the --fastgmad flag if that file exists, else the FASTGMAD_EXE environment variable, else None."""
    return find_tool(flag, "FASTGMAD_EXE")


def unwrap_workshop_file(path, out=None, move=False):
    """A Workshop download of Garry's Mod is a .gma, or an LZMA-compressed gma (`*_legacy.bin`). Returns the path of a plain .gma (decompressed next to it when needed, or to `out`; a plain
    gma is returned as it is, or moved / copied to `out` when `out` is given)."""
    with open(path, "rb") as f:
        head = f.read(4)

    if head == b"GMAD":
        if out and os.path.abspath(out) != os.path.abspath(path):
            os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
            (shutil.move if move else shutil.copyfile)(path, out)

            return out

        return path

    out = out or path + ".gma"
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    dec = lzma.LZMADecompressor(format=lzma.FORMAT_ALONE)

    try:
        with open(path, "rb") as f, open(out, "wb") as o:
            while True:
                b = f.read(1 << 20)

                if not b:
                    break

                o.write(dec.decompress(b))
    except lzma.LZMAError as e:
        raise GmaError("not a gma and not LZMA: %s" % e)

    return out


# ----------------------------------------------------------------------------------------------------------------------------------------------------
# BSP (header, lumps), VPK (the base game's file names): the offline pre-filter, no game needed

L_ENTITIES, L_PLANES, L_VERTEXES, L_NODES, L_FACES, L_LEAFS, L_EDGES, L_SURFEDGES, L_MODELS, L_BRUSHES, L_BRUSHSIDES = 0, 1, 3, 5, 7, 10, 12, 13, 14, 18, 19
L_DISPINFO, L_DISP_VERTS, L_GAME, L_PAK, L_DISP_TRIS = 26, 33, 35, 40, 48
NAVSNAP_LUMPS = (1, 3, 5, 12, 13, 14, 17, 18, 19, 26, 33)  # NS.GEOMETRY of lua/navmeshng/sv_navsnap.lua
NAVSNAP_CHUNK = 1048576  # NS.CHUNK


class BspError(Exception):
    pass


def valve_lzma(data):
    """Source's compressed lump: 'LZMA', actual size u32, lzma size u32, 5 property bytes, the stream. Returns the plain bytes (or the data itself when it is not compressed)."""
    if data[:4] != b"LZMA":
        return data

    actual, csize = struct.unpack_from("<II", data, 4)
    props = data[12:17]
    body = data[17:17 + csize]

    try:
        return lzma.decompress(props + struct.pack("<Q", actual) + body, format=lzma.FORMAT_ALONE)
    except lzma.LZMAError:  # a stream that ends with an end marker (other encoders) wants the size field "unknown"
        return lzma.decompress(props + b"\xff" * 8 + body, format=lzma.FORMAT_ALONE)


class SliceFile:
    """A read-only file object over a region of another file (so zipfile reads only the central directory of a 100 MB pak lump)."""

    def __init__(self, path, off, length):
        self.f = open(path, "rb")
        self.off, self.length, self.pos = off, length, 0

    def seek(self, p, whence=0):
        self.pos = p if whence == 0 else (self.pos + p if whence == 1 else self.length + p)

        return self.pos

    def tell(self):
        return self.pos

    def read(self, n=-1):
        if n < 0 or n > self.length - self.pos:
            n = self.length - self.pos

        self.f.seek(self.off + self.pos)
        b = self.f.read(n)
        self.pos += len(b)

        return b

    def close(self):
        self.f.close()


class Bsp:
    def __init__(self, path):
        self.path = path
        self.size = os.path.getsize(path)

        with open(path, "rb") as f:
            head = f.read(8 + 64 * 16 + 4)

        if len(head) < 1036:
            raise BspError("file too short for a BSP header (%d bytes)" % len(head))

        if head[:4] != b"VBSP":
            raise BspError("not a VBSP file (starts with %r)" % head[:4])

        self.version = struct.unpack_from("<i", head, 4)[0]

        if not 17 <= self.version <= 27:
            raise BspError("unsupported BSP version %d" % self.version)

        self.lumps = [struct.unpack_from("<iiii", head, 8 + 16 * i) for i in range(64)]  # fileofs, filelen, version, fourCC (uncompressed length when compressed)
        self.revision = struct.unpack_from("<i", head, 8 + 64 * 16)[0]

        for i, (ofs, ln, _v, _c) in enumerate(self.lumps):
            if ln < 0 or ofs < 0 or (ln and ofs + ln > self.size):
                raise BspError("lump %d lies outside the file (offset %d, length %d, file %d)" % (i, ofs, ln, self.size))

    def lump(self, i):
        ofs, ln, _v, _c = self.lumps[i]

        if not ln:
            return b""

        with open(self.path, "rb") as f:
            f.seek(ofs)

            return valve_lzma(f.read(ln))

    def entity_models(self):
        text = self.lump(L_ENTITIES).decode("utf-8", "replace")
        names = set()

        for m in re.finditer(r'"model"\s+"([^"]*)"', text, re.I):
            n = m.group(1).strip().replace("\\", "/").lower()

            if n.endswith(".mdl"):
                names.add(n)

        return names

    def entity_classes(self):
        text = self.lump(L_ENTITIES).decode("utf-8", "replace")
        out = {}

        for m in re.finditer(r'"classname"\s+"([^"]*)"', text, re.I):
            out[m.group(1)] = out.get(m.group(1), 0) + 1

        return out

    def static_prop_models(self):
        data = self.lump(L_GAME)

        if len(data) < 4:
            return set()

        count = struct.unpack_from("<i", data, 0)[0]
        names = set()

        for k in range(max(0, min(count, 64))):
            gid, flags, ver, ofs, ln = struct.unpack_from("<4sHHii", data, 4 + 16 * k)

            if gid not in (b"prps", b"sprp"):
                continue

            with open(self.path, "rb") as f:
                f.seek(ofs)
                blob = valve_lzma(f.read(ln)) if (flags & 1) else f.read(ln)

            n = struct.unpack_from("<i", blob, 0)[0]

            for j in range(max(0, min(n, 100000))):
                raw = blob[4 + 128 * j:4 + 128 * (j + 1)].split(b"\0")[0]
                s = raw.decode("utf-8", "replace").replace("\\", "/").lower()

                if s:
                    names.add(s)

        return names

    def pak_names(self):
        ofs, ln, _v, _c = self.lumps[L_PAK]

        if not ln:
            return set()

        sf = SliceFile(self.path, ofs, ln)

        try:
            z = zipfile.ZipFile(sf)

            return {n.replace("\\", "/").lower() for n in z.namelist()}
        except (zipfile.BadZipFile, OSError):
            return set()
        finally:
            sf.close()

    def geometry_hash(self):
        """The identity of the map, the SAME algorithm as `NavMeshNG.NavSnap.MapHash` (lua/navmeshng/sv_navsnap.lua, `NS.HashFrom`): SHA-256 of the parts "gns1", "v<BSP version>", "rev<map
        revision>", then for each geometry lump (planes 1, vertices 3, nodes 5, edges 12, surfedges 13, models 14, leaf brushes 17, brushes 18, brush sides 19, displacements 26 and
        33) "<lump>:<length>:<lump version>" and the SHA-256 of each 1 MB chunk of its STORED bytes, joined with ';'. Not the entities, the pak, the lighting, the game lump nor the
        offsets: a repack or a spawn edit keeps the hash, another floor changes it. The manifest holds the game's own value; this one is the offline check."""
        parts = ["gns1", "v%d" % self.version, "rev%d" % self.revision]

        with open(self.path, "rb") as f:
            for i in NAVSNAP_LUMPS:
                ofs, ln, ver, _c = self.lumps[i]
                parts.append("%d:%d:%d" % (i, ln, ver))
                f.seek(ofs)
                left = ln

                while left > 0:
                    b = f.read(min(NAVSNAP_CHUNK, left))

                    if len(b) != min(NAVSNAP_CHUNK, left):
                        raise BspError("lump %d could not be read" % i)

                    parts.append(hashlib.sha256(b).hexdigest())
                    left -= len(b)

        return hashlib.sha256(";".join(parts).encode()).hexdigest()


def vpk_models(path):
    """The `models/**.mdl` names of a VPK directory file (v1 or v2). Only the tree is read (a few MB), never the data."""
    out = set()

    with open(path, "rb") as f:
        sig, ver, tree = struct.unpack("<III", f.read(12))

        if sig != 0x55AA1234 or ver not in (1, 2):
            raise BspError("%s: not a VPK v1/v2" % path)

        if ver == 2:
            f.read(16)

        data = f.read(tree)

    pos = 0
    n = len(data)

    def cstr(p):
        e = data.index(b"\0", p)

        return data[p:e].decode("utf-8", "replace"), e + 1

    while pos < n:
        ext, pos = cstr(pos)

        if ext == "":
            break

        while True:
            d, pos = cstr(pos)

            if d == "":
                break

            while True:
                name, pos = cstr(pos)

                if name == "":
                    break

                _crc, preload, _arc, _off, _len, _term = struct.unpack_from("<IHHIIH", data, pos)
                pos += 18 + preload

                if ext == "mdl":
                    out.add(("" if d == " " else d.lower() + "/") + name.lower() + ".mdl")

    return out


class ContentIndex:
    """The models the farm server really has: the VPKs of its gameinfo.txt search paths, loose models/ of those folders and of the legacy addons. Cached on disk (keyed by size + mtime)."""

    def __init__(self, models, sources):
        self.models = models
        self.sources = sources

    @staticmethod
    def find_sources(server_dir):
        gm = os.path.join(server_dir, "garrysmod")
        vpks, loose = [], []
        gi = os.path.join(gm, "gameinfo.txt")

        if os.path.exists(gi):
            for line in open(gi, encoding="utf-8", errors="replace"):
                m = re.match(r'\s*(?:game\+mod|game|mod)\s+"?([^"\s]+)"?', line, re.I)

                if not m:
                    continue

                p = m.group(1).replace("|gameinfo_path|", gm + os.sep).replace("/", os.sep)
                p = p if os.path.isabs(p) else os.path.join(server_dir, p)
                p = os.path.normpath(p)

                if p.lower().endswith("_dir.vpk"):
                    if os.path.exists(p):
                        vpks.append(p)
                elif p.lower().endswith("*"):
                    loose.extend(d for d in glob.glob(p) if os.path.isdir(d))
                elif os.path.isdir(p):
                    loose.append(p)

        if not vpks:
            vpks = sorted(glob.glob(os.path.join(server_dir, "**", "*_dir.vpk"), recursive=True))

        loose.extend(d for d in glob.glob(os.path.join(gm, "addons", "*")) if os.path.isdir(d))

        return sorted(set(vpks)), sorted(set(loose))

    @classmethod
    def build(cls, server_dir, cache_path=None):
        vpks, loose = cls.find_sources(server_dir)
        sig = [[p, os.path.getsize(p), int(os.path.getmtime(p))] for p in vpks]

        if cache_path and os.path.exists(cache_path):
            try:
                with open(cache_path, encoding="utf-8") as f:
                    head = json.loads(f.readline())

                    if head.get("sig") == sig and head.get("loose") == loose:
                        return cls({line.strip() for line in f if line.strip()}, vpks + loose)
            except (OSError, ValueError):
                pass

        models = set()

        for p in vpks:
            models |= vpk_models(p)

        for root in loose:
            base = os.path.join(root, "models")

            for dp, _dn, fn in os.walk(base):
                for x in fn:
                    if x.lower().endswith(".mdl"):
                        models.add(os.path.relpath(os.path.join(dp, x), root).replace("\\", "/").lower())

        if cache_path:
            atomic_write(cache_path, json.dumps({"sig": sig, "loose": loose, "count": len(models)}) + "\n" + "\n".join(sorted(models)) + "\n")

        return cls(models, vpks + loose)


def prefilter(bsp_path, content, max_error_models=None, max_error_share=None, gma_models=None, extra_models=None):
    """The offline first filter. Returns {ok, reason, ...numbers}. A model named by the map (entity `model` keys and the static props) that is neither in the server's content, nor in the
    map's own pak, is an ERROR model on the farm server (no collision there: the mesh would walk through the prop). Models only in the Workshop addon's own files (gma_models) count as
    errors too (the server never sees them: owner's rule) and are counted apart as `gma_only`."""
    t0 = time.time()
    res = {"ok": False}

    try:
        b = Bsp(bsp_path)
    except (BspError, OSError, struct.error) as e:
        res["reason"] = "bad bsp: %s" % e

        return res

    res.update({"version": b.version, "revision": b.revision, "size": b.size})

    try:
        ent = b.entity_models()
        sp = b.static_prop_models()
        pak = b.pak_names()
        res["geometry_hash"] = b.geometry_hash()
    except (BspError, OSError, struct.error, lzma.LZMAError, ValueError) as e:
        res["reason"] = "bad bsp lumps: %s" % e

        return res

    allm = ent | sp
    have = content.models if content else set()
    missing, gma_only = [], []

    for m in sorted(allm):
        if m in pak or m in have or (extra_models and m in extra_models):
            continue

        if gma_models and m in gma_models:
            gma_only.append(m)

        missing.append(m)

    res["models"] = {"entity": len(ent), "static": len(sp), "unique": len(allm), "in_pak": sum(1 for m in allm if m in pak), "error": len(missing), "gma_only": len(gma_only),
                     "error_share": (len(missing) / len(allm)) if allm else 0.0, "error_sample": missing[:12]}
    res["classes"] = dict(sorted(b.entity_classes().items(), key=lambda kv: -kv[1])[:8])
    res["seconds"] = round(time.time() - t0, 2)
    res["ok"] = True

    if max_error_models is not None and len(missing) > max_error_models:
        res["ok"], res["reason"] = False, "too many error models: %d (limit %d; %d of %d unique models, e.g. %s)" % (len(missing), max_error_models, len(missing), len(allm), ", ".join(missing[:3]))
    elif max_error_share is not None and allm and len(missing) / len(allm) > max_error_share and len(missing) >= 5:
        res["ok"], res["reason"] = False, "error models are %.0f %% of the %d unique models (limit %.0f %%)" % (100 * len(missing) / len(allm), len(allm), 100 * max_error_share)

    return res


# ----------------------------------------------------------------------------------------------------------------------------------------------------
# The Workshop list (public browse page, no key) and the sources


class ListError(Exception):
    pass


def parse_browse(html):
    """The items of a Workshop browse page. The page carries its data as JSON in <script id="valve-ssr-data"> (a list of JSON strings): items are the dicts with `publishedfileid`."""
    m = re.search(r'<script type="application/json" id="valve-ssr-data"[^>]*>(.*?)</script>', html, re.S)

    if not m:
        raise ListError("the page has no valve-ssr-data block (login wall, layout change or an error page)")

    try:
        d = json.loads(m.group(1))
    except ValueError as e:
        raise ListError("the data block is not JSON: %s" % e)

    found = []

    def walk(o):
        if isinstance(o, list):
            if o and isinstance(o[0], dict) and "publishedfileid" in o[0]:
                found.extend(o)

                return

            for x in o:
                walk(x)
        elif isinstance(o, dict):
            for v in o.values():
                walk(v)
        elif isinstance(o, str) and o[:1] in "{[":
            try:
                walk(json.loads(o))
            except ValueError:
                pass

    walk(d)
    items = []

    for x in found:
        try:
            items.append({"id": str(x["publishedfileid"]), "title": x.get("title", ""), "file_size": int(x.get("file_size") or 0), "subscriptions": x.get("subscriptions"),
                          "lifetime_subscriptions": x.get("lifetime_subscriptions"), "tags": [t.get("tag") for t in x.get("tags", []) if isinstance(t, dict)],
                          "time_updated": x.get("time_updated")})
        except (TypeError, ValueError):
            continue

    return items


def browse_url(page, sort="totaluniquesubscribers", days=None):
    q = "appid=4000&requiredtags[]=Map&browsesort=%s&section=readytouseitems&p=%d&num_per_page=30" % (sort, page)

    if days is not None:
        q += "&days=%d" % days

    return "https://steamcommunity.com/workshop/browse/?" + q


def item_subscribers(it):
    """The popularity of a listed map: its lifetime subscribers (the page's own sort key for `totaluniquesubscribers`), else its current ones."""
    return it.get("lifetime_subscriptions") or it.get("subscriptions") or 0


def list_workshop(count=100, sort="totaluniquesubscribers", days=None, out_dir=None, fetch=None, pause=1.0, queries=None, min_subs=0, max_pages=200):
    """The popular maps of the Workshop, from one or several browse queries ((sort, days) pairs, owner 2026-12-13: "trend" over 365 days and "totaluniquesubscribers" over 7 days).
    Each query walks its pages (30 items) and keeps the maps with at least `min_subs` subscribers; it stops after a page where none reaches the minimum, at `count` kept maps or at
    `max_pages`. The queries are merged by rank (first of each, second of each...), duplicates dropped, cut at `count`. Saved with its date in <out_dir>/maps_<date>.json.
    Raises ListError when a page cannot be read or parsed."""
    fetch = fetch or (lambda url: urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 (navmesh farm lister)"}), timeout=60).read().decode("utf-8", "replace"))
    queries = list(queries or [(sort, days)])
    lists = []

    for qsort, qdays in queries:
        kept, ids, page = [], set(), 1

        while len(kept) < count and page <= max_pages:
            url = browse_url(page, qsort, qdays)

            try:
                items = parse_browse(fetch(url))
            except ListError:
                raise
            except Exception as e:
                raise ListError("cannot fetch %s: %s" % (url, e))

            if not items:
                if page == 1:
                    raise ListError("page 1 holds no item: the list cannot be built (needs a login?); give the farm a list with --list <file>")

                break

            passed = [it for it in items if item_subscribers(it) >= min_subs]

            for it in passed:
                if it["id"] not in ids:
                    ids.add(it["id"])
                    kept.append(it)

            if not passed:
                break

            page += 1
            time.sleep(pause)

        lists.append(kept)

    maps, seen = [], set()

    for rank in range(max((len(k) for k in lists), default=0)):
        for kept in lists:
            if rank < len(kept) and kept[rank]["id"] not in seen:
                seen.add(kept[rank]["id"])
                kept[rank]["rank"] = len(maps) + 1
                maps.append(kept[rank])

    maps = maps[:count]
    doc = {"date": time.strftime("%Y-%m-%d"), "fetched": iso(), "source": [browse_url(1, qs, qd) for qs, qd in queries], "sort": ",".join("%s:%s" % (qs, qd) for qs, qd in queries),
           "min_subs": min_subs, "count": len(maps), "maps": maps}

    if out_dir:
        atomic_write(os.path.join(out_dir, "maps_%s.json" % doc["date"]), json.dumps(doc, indent=1))

    return doc


class Skip(Exception):
    """A map that is left out on purpose (the reason is written in the ledger as `skipped`)."""


class LocalSource:
    """Plain .bsp files in a folder (read-only: they are copied, never moved)."""

    def __init__(self, folder):
        self.folder = folder

    def list(self, names=None):
        out = []

        for p in sorted(glob.glob(os.path.join(self.folder, "*.bsp"))):
            n = os.path.splitext(os.path.basename(p))[0]

            if names and n not in names:
                continue

            out.append({"id": n, "name": n, "title": n, "file_size": os.path.getsize(p)})

        return out

    def fetch(self, entry, dest_dir):
        src = os.path.join(self.folder, entry["name"] + ".bsp")

        if not os.path.exists(src):
            raise Skip("no %s.bsp in %s" % (entry["name"], self.folder))

        d = os.path.join(dest_dir, safe_name(entry["id"]))
        os.makedirs(d, exist_ok=True)
        dst = os.path.join(d, entry["name"] + ".bsp")
        shutil.copyfile(src, dst)

        return {"bsp": dst, "name": entry["name"], "gma_models": None, "gma": None, "had_nav": os.path.exists(os.path.join(self.folder, entry["name"] + ".nav"))}

    def download(self, entry, dest_dir):
        """The first stage (a plain .bsp is only copied): the same as fetch."""
        return self.fetch(entry, dest_dir)

    def unzip(self, staged):
        """The second stage: nothing to extract from a plain .bsp."""
        return staged


class SteamSource:
    """ONE sequential downloader: `steamcmd +workshop_download_item 4000 <id>` (anonymous), the .gma read by the pure-Python GMAD reader, the .bsp extracted to the queue folder, the
    download and the Steam cache of that item deleted at once."""

    def __init__(self, steamcmd, work_dir, max_size_mb=3000, timeout=1800, keep=False, runner=subprocess.run, gmad=None, fastgmad=None):
        self.steamcmd, self.work, self.max_size_mb, self.timeout, self.keep, self.runner, self.gmad, self.fastgmad = steamcmd, work_dir, max_size_mb, timeout, keep, runner, gmad, fastgmad

    def command(self, wid):
        return [self.steamcmd, "+force_install_dir", self.work, "+login", "anonymous", "+workshop_download_item", "4000", str(wid), "validate", "+quit"]

    def download(self, entry, dest_dir):
        """Stage 1 (the ONE downloader): size gate, steamcmd, the item's file unwrapped to <dest_dir>/<id>/addon.gma, the Steam item and its manifest deleted at once. Returns the staged addon
        {entry, wid, dir, gma, bytes, seconds}; the extraction is `unzip`. Skip with a reason when nothing was downloaded."""
        wid = str(entry["id"])
        size = entry.get("file_size") or 0

        if size and size > self.max_size_mb * 1e6:
            raise Skip("too big: %.0f MB (limit %d MB)" % (size / 1e6, self.max_size_mb))

        os.makedirs(self.work, exist_ok=True)
        item_dir = os.path.join(self.work, "steamapps", "workshop", "content", "4000", wid)
        dl_dir = os.path.join(self.work, "steamapps", "workshop", "downloads", "4000", wid)
        stage = os.path.join(dest_dir, safe_name(wid))
        t0 = time.time()
        # steamcmd keeps a manifest of what it installed: with the item's folder deleted by us it answers "up to date" and downloads nothing (measured). Our own work folder: the manifest goes too.
        remove_quiet(os.path.join(self.work, "steamapps", "workshop", "appworkshop_4000.acf"))

        try:
            r = self.runner(self.command(wid), capture_output=True, text=True, timeout=self.timeout, errors="replace")
        except subprocess.TimeoutExpired:
            remove_quiet(dl_dir)
            raise Skip("steamcmd timed out after %d s" % self.timeout)

        txt = (r.stdout or "") + (r.stderr or "")
        files = sorted(glob.glob(os.path.join(item_dir, "*"))) if os.path.isdir(item_dir) else []

        if not files:
            err = [l for l in txt.splitlines() if "ERROR" in l or "failed" in l.lower()]
            remove_quiet(dl_dir)
            raise Skip("steamcmd: %s" % (err[-1].strip() if err else "no file downloaded (exit %s)" % r.returncode))

        try:
            remove_quiet(stage)
            os.makedirs(stage, exist_ok=True)
            gma_path = unwrap_workshop_file(files[0], out=os.path.join(stage, "addon.gma"), move=not self.keep)

            return {"entry": entry, "wid": wid, "dir": stage, "gma": gma_path, "bytes": os.path.getsize(files[0]) if os.path.exists(files[0]) else os.path.getsize(gma_path),
                    "seconds": round(time.time() - t0, 1)}
        except GmaError as e:
            remove_quiet(stage)
            raise Skip("bad addon file: %s" % e)
        finally:
            if not self.keep:
                remove_quiet(item_dir)
                remove_quiet(dl_dir)

    def unzip(self, staged):
        """Stage 2 (a small pool of threads, no game): the extractors in order (fastgmad, gmad.exe, the pure-Python reader), then `describe_tree`. Every file of the addon goes to
        <dir>/tree; the .gma stays in <dir> until the map is done. Returns the item info the pre-filter and the worker use."""
        wid, stage, gma_path = staged["wid"], staged["dir"], staged["gma"]
        tree = os.path.join(stage, "tree")
        t0 = time.time()

        try:
            remove_quiet(tree)
            os.makedirs(tree, exist_ok=True)
            meta, notes = None, []

            # the extractors in order: fastgmad (Rust), gmad.exe of the game, the pure-Python reader (tolerant of a wrong crc in the file table). All of them write EVERY file of the
            # addon into <queue>/<id>/tree: the map's resources are merged into the server's folder from there, then the whole <queue>/<id> folder is deleted
            for label, exe in (("fastgmad", self.fastgmad), ("gmad.exe", self.gmad)):
                if not (exe and os.path.isfile(exe)):
                    notes.append("no %s" % label)

                    continue

                try:
                    self.run_tool(label, exe, gma_path, tree)
                    meta = {"extractor": label, "required": None, "title": None, "crc_ok": None}

                    break
                except GmaError as e:
                    notes.append("%s failed: %s" % (label, e))
                    remove_quiet(tree)
                    os.makedirs(tree, exist_ok=True)

            if meta is None:
                meta = self.extract_python(gma_path, tree)
                meta["extractor"] = "python (%s)" % ", ".join(notes)

            info = self.describe_tree(tree, os.path.dirname(stage), staged["wid"])
            info["gma"].update(meta)
            info["gma"]["bytes"] = staged["bytes"]
            info["download_seconds"] = staged["seconds"]
            info["unzip_seconds"] = round(time.time() - t0, 1)
            info["fetch_seconds"] = round(staged["seconds"] + info["unzip_seconds"], 1)

            return info
        except GmaError as e:
            remove_quiet(stage)
            raise Skip("bad addon file: %s" % e)
        except Skip:
            remove_quiet(stage)
            raise

    def fetch(self, entry, dest_dir):
        """Both stages in a row (the farm runs them in different threads: download, then unzip)."""
        return self.unzip(self.download(entry, dest_dir))

    def extract_python(self, gma_path, tree):
        """The fallback: the pure-Python reader writes every file (a path that is absolute or climbs out of the folder is left out)."""
        g = Gma(gma_path)
        crc_ok = True

        for e in g.files:
            rel = safe_rel(e["path"])

            if rel is None:
                continue

            crc_ok = g.extract(e, os.path.join(tree, *rel.split("/"))) and crc_ok

        return {"required": g.required, "title": g.name, "crc_ok": crc_ok}

    def tool_command(self, label, exe, gma_path, out):
        """`fastgmad extract -file <x.gma> -out <folder> -noprogress` or `gmad.exe extract -file <x.gma> -out <folder>` (same arguments: fastgmad is a drop-in replacement)."""
        cmd = [exe, "extract", "-file", gma_path, "-out", out]

        return cmd + ["-noprogress"] if label == "fastgmad" else cmd

    def run_tool(self, label, exe, gma_path, tree):
        try:
            r = self.runner(self.tool_command(label, exe, gma_path, tree), capture_output=True, text=True, timeout=self.timeout, errors="replace")
        except subprocess.TimeoutExpired:
            raise GmaError("timed out after %d s" % self.timeout)

        if r.returncode != 0:
            lines = [l.strip() for l in ((r.stdout or "") + "\n" + (r.stderr or "")).splitlines() if l.strip()]
            raise GmaError(lines[-1][:120] if lines else "exit %s" % r.returncode)

    def describe_tree(self, tree, dest_dir, wid):
        """What the pre-filter and the worker need from the extracted addon: its biggest maps/*.bsp (moved next to the tree), the model names, the .nav files it ships."""
        files = []

        for root, _dirs, fs in os.walk(tree):
            for f in fs:
                full = os.path.join(root, f)
                files.append((os.path.relpath(full, tree).replace("\\", "/"), full))

        bsps = [(rel, full) for rel, full in files if re.match(r"^maps/[^/]+\.bsp$", rel, re.I)]

        if not bsps:
            raise Skip("no maps/*.bsp in the addon (%d files)" % len(files))

        rel, full = max(bsps, key=lambda t: os.path.getsize(t[1]))
        name = os.path.splitext(os.path.basename(rel))[0].lower()
        dst = os.path.join(dest_dir, safe_name(wid), name + ".bsp")
        shutil.move(full, dst)
        models = {r2.lower() for r2, _f in files if re.match(r"^models/.*\.mdl$", r2, re.I)}
        navs = [r2 for r2, _f in files if re.match(r"^maps/[^/]+\.nav$", r2, re.I)]

        return {"bsp": dst, "tree": tree, "name": name, "gma_models": models, "had_nav": bool(navs),
                "gma": {"files": len(files), "other_maps": [r2 for r2, _f in bsps if r2 != rel], "nav_files": navs}}


# ----------------------------------------------------------------------------------------------------------------------------------------------------
# The MCP bridge (stdio JSON-RPC)


class BridgeError(Exception):
    def __init__(self, tool, code, message, details=None):
        Exception.__init__(self, "%s: %s: %s" % (tool, code, message))
        self.tool, self.code, self.message, self.details = tool, code, message, details or {}


def find_bridge_exe():
    base = os.path.join(os.path.expanduser("~"), ".claude", "plugins", "cache", "gmod-mcp", "gmod-mcp")
    c = glob.glob(os.path.join(base, "*", "bin", "gmod-mcp-bridge" + (".exe" if os.name == "nt" else "")))

    if not c:
        raise BridgeError("bridge", "not_found", "gmod-mcp-bridge is not under %s" % base)

    def ver(p):  # 0.3.10 is newer than 0.3.9 (a text sort picks the wrong one: measured)
        v = os.path.basename(os.path.dirname(os.path.dirname(p)))

        return [int(x) if x.isdigit() else 0 for x in re.split(r"[.\-]", v)]

    return sorted(c, key=ver)[-1]


class Bridge:
    """One `gmod-mcp-bridge` subprocess. Thread-safe: requests carry their own id and a reader thread hands each answer to its caller (measured: two threads may share one bridge,
    map_load and lua_job of different servers run at the same time). Servers started through it end with it (keep false)."""

    def __init__(self, exe=None, argv=None):
        self.argv = argv or [exe or find_bridge_exe()]
        self.proc = None
        self.ids = itertools.count(1)
        self.wait = {}
        self.wlock = threading.Lock()
        self.plock = threading.Lock()
        self.dead = False
        self.initialized = None

    def start(self):
        self.proc = subprocess.Popen(self.argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        self.dead = False
        threading.Thread(target=self._reader, daemon=True).start()
        self.initialized = self._request("initialize", {"protocolVersion": "2024-11-05", "capabilities": {}, "clientInfo": {"name": "navmesh-farm", "version": "1"}}, 60)
        self._send({"jsonrpc": "2.0", "method": "notifications/initialized"})

        return self

    def _send(self, obj):
        with self.plock:
            try:
                self.proc.stdin.write((json.dumps(obj) + "\n").encode("utf-8"))
                self.proc.stdin.flush()
            except (OSError, ValueError):
                self.dead = True
                raise BridgeError("bridge", "bridge_dead", "the bridge process is gone")

    def _reader(self):
        try:
            for line in self.proc.stdout:
                try:
                    m = json.loads(line)
                except ValueError:
                    continue

                if "id" in m:
                    with self.wlock:
                        slot = self.wait.get(m["id"])

                    if slot:
                        slot[1] = m
                        slot[0].set()
        finally:
            self.dead = True

            with self.wlock:
                for slot in self.wait.values():
                    slot[0].set()

    def _request(self, method, params, timeout):
        i = next(self.ids)
        slot = [threading.Event(), None]

        with self.wlock:
            self.wait[i] = slot

        try:
            self._send({"jsonrpc": "2.0", "id": i, "method": method, "params": params})

            if not slot[0].wait(timeout):
                raise BridgeError(method, "client_timeout", "no answer in %s s" % timeout)

            if slot[1] is None:
                raise BridgeError(method, "bridge_dead", "the bridge process ended")

            return slot[1]
        finally:
            with self.wlock:
                self.wait.pop(i, None)

    def alive(self):
        return self.proc is not None and not self.dead and self.proc.poll() is None

    def tools(self):
        r = self._request("tools/list", {}, 60)

        return r["result"]["tools"]

    def call(self, tool, args=None, timeout=300):
        r = self._request("tools/call", {"name": tool, "arguments": args or {}}, timeout)

        if "error" in r:
            e = r["error"]

            raise BridgeError(tool, "rpc_%s" % e.get("code"), e.get("message", ""), {})

        res = r["result"]
        body = res.get("structuredContent")

        if body is None:
            try:
                body = json.loads(res["content"][0]["text"])
            except (KeyError, IndexError, ValueError):
                body = {"text": str(res.get("content"))}

        if res.get("isError") or (isinstance(body, dict) and "error" in body and isinstance(body["error"], dict)):
            e = body.get("error", {}) if isinstance(body, dict) else {}

            raise BridgeError(tool, e.get("code", "error"), e.get("message", str(body)[:300]), e.get("details"))

        return body

    def close(self):
        try:
            if self.proc and self.proc.poll() is None:
                self.proc.terminate()
                self.proc.wait(10)
        except Exception:
            pass


class Hub:
    """The farm's one bridge, restarted when it dies (every server it launched dies with it: `generation` tells the workers). Transient errors are retried."""

    def __init__(self, factory=None, retries=20, backoff=3.0):
        self.factory = factory or (lambda: Bridge().start())
        self.bridge = None
        self.generation = 0
        self.lock = threading.Lock()
        self.retries, self.backoff = retries, backoff
        self.launch_lock = threading.Lock()

    def ensure(self):
        with self.lock:
            if self.bridge is None or not self.bridge.alive():
                if self.bridge:
                    self.bridge.close()

                self.bridge = self.factory()
                self.generation += 1

            return self.bridge

    def call(self, tool, args=None, timeout=300):
        last = None

        for k in range(self.retries):
            b = self.ensure()

            try:
                return b.call(tool, args, timeout)
            except BridgeError as e:
                last = e

                if e.code == "bridge_dead":
                    continue

                if e.code in TRANSIENT_CODES or (e.code == "relay_lost" and tool in IDEMPOTENT):
                    # relay_lost: the game that relays our calls (the coordinator: the first server of the bridge, or another agent's) went away and the role moves; the call MAY have run.
                    # A call that only reads is asked again; a launch / map_load / lua_job is NOT: its caller checks the state (Worker.verify_*)
                    time.sleep(self.backoff * (1 + min(k, 5)))

                    continue

                raise

        raise last

    def close(self):
        if self.bridge:
            self.bridge.close()


# ----------------------------------------------------------------------------------------------------------------------------------------------------
# Verdicts and outputs


def shipping_verdict(res, th):
    """Why a generated mesh is NOT shipped (a list; empty = shipped). res is the job's result table, th the thresholds (Namespace / dict)."""
    why = []
    g = (lambda k: th[k] if isinstance(th, dict) else getattr(th, k))

    if not res.get("ok"):
        return ["generation failed: %s" % res.get("error")]

    if (res.get("areas") or 0) < g("min_areas"):
        why.append("only %d areas (minimum %d)" % (res.get("areas") or 0, g("min_areas")))

    if res.get("biggest_share") is not None and res["biggest_share"] < g("min_biggest"):
        why.append("the biggest connected piece holds %.0f %% of the areas (minimum %.0f %%)" % (100 * res["biggest_share"], 100 * g("min_biggest")))

    n = max(res.get("areas") or 1, 1)

    if (res.get("isolated") or 0) / n > g("max_isolated"):
        why.append("%d isolated areas (%.1f %%, maximum %.1f %%)" % (res["isolated"], 100 * res["isolated"] / n, 100 * g("max_isolated")))

    if res.get("spawns", 0) > 0:
        if (res.get("spawns_with_area") or 0) == 0:
            why.append("no spawn has an area under it")
        # the reach from the spawns judges the mesh only when a spawn stands on the main piece: spawns in a sealed room (a waiting cell that a trigger_teleport empties:
        # Hell's Prison, Hell's Resort, horror maps) reach nothing on any mesh; the size of the main piece (min_biggest above) is the check then
        elif res.get("reach_share") is not None and res["reach_share"] < g("min_reach") and res.get("spawn_in_main") is not False:
            why.append("only %.0f %% of the areas are reachable from the spawns (minimum %.0f %%)" % (100 * res["reach_share"], 100 * g("min_reach")))
    else:
        why.append("the map has no spawn point: reachability cannot be judged")

    lint = res.get("lint") or {}

    if lint.get("pairs") and (lint.get("defects") or 0) / lint["pairs"] > g("max_defect_share"):
        why.append("%d defects in %d touching pairs (%.1f %%, maximum %.1f %%)" % (lint["defects"], lint["pairs"], 100 * lint["defects"] / lint["pairs"], 100 * g("max_defect_share")))

    nav = res.get("nav") or {}

    if not nav.get("bytes"):
        why.append("no .nav was written")

    me = res.get("manifest_entry")

    if me is not None and not me.get("ok"):
        why.append("no manifest entry: %s" % me.get("error"))
    elif me and not me.get("stub") and (me.get("entry") or {}).get("sha256") and nav.get("sha256") and me["entry"]["sha256"] != nav["sha256"]:
        why.append("the manifest entry's sha256 (%s) is not the saved .nav's (%s)" % (me["entry"]["sha256"][:12], nav["sha256"][:12]))

    return why


def same_value(a, b):
    """Two convar values are the same when they are the same number or the same text."""
    try:
        return abs(float(a) - float(b)) < 1e-9
    except (TypeError, ValueError):
        return str(a) == str(b)


def lua_str(s):
    return '"' + str(s).replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


def manifest_row(rec):
    """The manifest line of one done map, or None when it cannot be written: NavMeshNG.NavSnap keeps an entry only with a hex hash and sha256, an area count above 0 and a number `gen`.
    The game's own entry (job result `manifest_entry.entry`: hash, areas, sha256, gen) wins; the farm fills what it lacks (the stub of a run without the game): its own hash of the bsp
    (the same algorithm), the result's area count and GEN_VERSION, the sha256 of the file it collected."""
    e = dict(rec.get("manifest_entry") or {})
    nav = rec.get("nav") or {}
    res = rec.get("result") or {}
    row = {"hash": e.get("hash") or (rec.get("prefilter") or {}).get("geometry_hash"), "areas": e.get("areas") or res.get("areas"), "sha256": e.get("sha256") or nav.get("sha256"),
           "gen": e.get("gen") if e.get("gen") is not None else res.get("gen_version")}

    if not (row["hash"] and row["sha256"] and row["areas"] and row["gen"] is not None):
        return None

    return {"hash": str(row["hash"]), "areas": int(row["areas"]), "sha256": str(row["sha256"]), "gen": int(row["gen"])}


def manifest_text(rows):
    """Byte for byte what `NavMeshNG.NavSnap.ManifestText` writes for the same table (maps sorted by name)."""
    lines = ["-- The meshes the addon ships (NAVSNAP1): for each map the hash of the map's geometry it was made on, the area count, the SHA-256 of maps/<map>.nav and the generator version. Written by the farm: do not edit.\n", "return {\n"]

    for name in sorted(rows):
        r = rows[name]
        lines.append('\t[%s] = {hash = "%s", areas = %d, sha256 = "%s", gen = %d},\n' % (lua_str(name), r["hash"], r["areas"], r["sha256"], r["gen"]))

    lines.append("}\n")

    return "".join(lines)


def write_manifest(ledger, out_dir):
    """<out>/manifest.lua in the format of `NavMeshNG.NavSnap` (ready to be copied to lua/navmeshng_navshipped/manifest.lua of the addon): one entry per shipped map, keyed by the map's name (the .nav
    next to it in <out>/maps/). Returns the number of maps written. A map whose entry cannot be complete is left out and logged."""
    rows = {}

    for rec in ledger.all():
        if rec.get("status") != "done" or rec.get("not_shipped") or not rec.get("nav"):
            continue

        name = rec.get("map_name", rec["id"])
        row = manifest_row(rec)

        if row is None:
            log("manifest: %s has no complete entry (hash, areas, sha256, gen): left out" % name)

            continue

        rows[name] = row

    atomic_write(os.path.join(out_dir, "manifest.lua"), manifest_text(rows))

    return len(rows)


def build_report(records, title="Navmesh farm report"):
    """Markdown from the ledger records: one row per map, a running total of the .nav sizes of the shipped maps (the addon's size budget)."""
    def f(v, spec="%d", dash="-"):
        return dash if v is None else (spec % v)

    def pct(v):
        return None if v is None else 100 * v

    done = [r for r in records if r.get("status") == "done"]
    shipped = [r for r in done if not r.get("not_shipped")]
    lines = ["# %s (%s)" % (title, iso()), "",
             "%d maps: %d done (%d shipped, %d not shipped), %d skipped, %d failed, %d pending." % (len(records), len(done), len(shipped), len(done) - len(shipped),
                                                                                                   sum(r.get("status") == "skipped" for r in records), sum(r.get("status") == "failed" for r in records),
                                                                                                   sum(r.get("status") in ("pending", "fetched", "running") for r in records)), "",
             "| map | status | areas | links | gen s | total s | Lua MB | RSS MB | isolated | main % | reach % | defects | tiny % | .nav KB | shipped KB total | note |",
             "|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|"]
    total = 0

    for r in records:
        res = r.get("result") or {}
        nav = r.get("nav") or {}
        lint = res.get("lint") or {}
        note = ""

        if r.get("status") == "skipped":
            note = r.get("reason", "")
        elif r.get("status") == "failed":
            note = "FAILED: " + str(r.get("error", ""))[:140]
        elif r.get("not_shipped"):
            note = "NOT SHIPPED: " + "; ".join(r.get("not_shipped_reasons", []))[:200]

        if r.get("status") == "done" and not r.get("not_shipped") and nav.get("bytes"):
            total += nav["bytes"]

        tot = ("%.0f" % (total / 1024)) if (r.get("status") == "done" and not r.get("not_shipped")) else ""
        lines.append("| %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s |" % (
            r.get("map_name", r["id"]) + ("" if r["id"] == r.get("map_name", r["id"]) else " (%s)" % r["id"]), r.get("status"), f(res.get("areas")), f(res.get("links")),
            f(res.get("gen_seconds"), "%.0f"), f((r.get("timings") or {}).get("total_s"), "%.0f"), f(res.get("lua_mb_peak")), f(r.get("rss_peak_mb")), f(res.get("isolated")),
            f(pct(res.get("biggest_share")), "%.0f"), f(pct(res.get("reach_share")), "%.0f"),
            f(lint.get("defects")), f(pct(lint.get("tiny_share")), "%.0f"), f(nav.get("bytes") and nav["bytes"] / 1024, "%.0f"), tot, note.replace("|", "/")))

    lines += ["", "Shipped .nav total: **%.1f MB** over %d maps (%.0f KB per map on average)." % (total / 1e6, len(shipped), (total / 1024 / len(shipped)) if shipped else 0)]
    secs = [(r.get("result") or {}).get("gen_seconds") for r in done]
    secs = [s for s in secs if s]

    if secs:
        lines.append("Generation: %.0f s in total, %.0f s the longest (%s)." % (sum(secs), max(secs), max(done, key=lambda r: (r.get("result") or {}).get("gen_seconds") or 0).get("map_name")))

    return "\n".join(lines) + "\n"


# ----------------------------------------------------------------------------------------------------------------------------------------------------
# The orchestration


class Interrupted(Exception):
    pass


class ServerLost(Exception):
    """The server died, hung or was killed by the farm during a map: the map fails (or is tried again), the server is relaunched."""


class MapFail(Exception):
    pass


class FarmFatal(Exception):
    """The farm cannot work at all (a refused argument, no srcds): stop everything, do not blame the maps."""


class Ctx:
    """Everything the threads share."""

    def __init__(self, **kw):
        self.__dict__.update(kw)


class Worker(threading.Thread):
    def __init__(self, idx, ctx):
        threading.Thread.__init__(self, name="worker%d" % idx, daemon=True)
        self.idx, self.ctx = idx, ctx
        self.server = None  # {"instance", "pid", "port", "maps": n, "gen": hub generation}
        self.leftovers = []  # files that a server still held when we tried to delete them
        self.idle_since = time.time()  # since when this worker has no map (the time a ready map did not wait is 0)

    # -- files -----------------------------------------------------------------------------------------------------------------------------------
    def maps_dir(self):
        return os.path.join(self.ctx.server_dir, "garrysmod", "maps")

    def data_dir(self):
        return os.path.join(self.ctx.server_dir, "garrysmod", "data")

    def sweep(self):
        self.leftovers = [p for p in self.leftovers if not remove_quiet(p)]

    def discard(self, path):
        if not remove_quiet(path):
            self.leftovers.append(path)

    def ui(self, **kw):
        """Tells the console what this worker does (map, phase, generation progress...)."""
        self.ctx.ui.worker(self.idx, **kw)

    def state(self, **kw):
        with self.ctx.state_lock:
            st = self.ctx.workers_state
            st.setdefault(str(self.idx), {}).update(kw)
            atomic_write(self.ctx.workers_file, json.dumps(st, indent=1))

    # -- the server --------------------------------------------------------------------------------------------------------------------------------
    def call(self, tool, args=None, timeout=300):
        a = dict(args or {})

        if self.server and "instance" not in a and tool not in ("instances_launch", "instances_close", "instances_list"):
            a["instance"] = self.server["instance"]

        return self.ctx.hub.call(tool, a, timeout)

    def close_server(self, why=""):
        s, self.server = self.server, None

        if not s:
            return

        try:
            self.ctx.hub.call("instances_close", {"pids": [s["pid"]]}, 60)
        except Exception:
            pass

        if self.ctx.sys.pid_alive(s["pid"]):
            self.ctx.sys.kill(s["pid"])  # by pid: this one is ours

        self.ctx.own_pids.discard(s["pid"])
        self.state(pid=None, instance=None, map=None, closed=iso(), why=why)

    def wait_for_ram(self):
        t0 = time.time()

        while self.ctx.sys.free_ram_mb() < self.ctx.min_free_mb:
            if self.ctx.stop.is_set():
                raise Interrupted()

            if time.time() - t0 > 3600:
                raise MapFail("less than %d MB of free memory for an hour" % self.ctx.min_free_mb)

            time.sleep(min(30, self.ctx.poll_s * 3))

    def load(self, name):
        """The server on `name` (launch, or map_load when a server of this worker is alive and has not reached --recycle-after), one bot in."""
        s = self.server

        fat = bool(s) and s.get("rss_last", 0) > self.ctx.recycle_rss_mb

        if s and (s["gen"] != self.ctx.hub.generation or not self.ctx.sys.pid_alive(s["pid"]) or s["maps"] >= self.ctx.recycle_after or fat):
            self.close_server("recycle (memory %d MB)" % s["rss_last"] if fat else "recycle" if s["maps"] >= self.ctx.recycle_after else "lost")
            s = None

        t0 = time.time()

        if s is None:
            self.wait_for_ram()

            with self.ctx.hub.launch_lock:
                try:
                    r = self.ctx.hub.call("instances_launch", {"kind": "srcds", "bench": True, "lua_mount": self.ctx.mount, "owner": self.ctx.owner, "maxplayers": 3, "cheats": True,
                                                               "map": name, "server_dir": self.ctx.server_dir, "timeout_s": 300}, 330)
                except BridgeError as e:
                    if e.code in ("invalid_params", "srcds_not_found", "module_outdated", "rpc_-32602"):
                        raise FarmFatal("instances_launch refused: %s" % e)

                    if e.code == "relay_lost":
                        found = self.verify_launch()

                        if not found:
                            raise MapFail("instances_launch: relay lost and no new server of ours appeared: %s" % e)

                        r = {"_relay_lost": True, "_found": found}
                    elif e.code == "launch_incomplete":
                        # the server started but its mount was not active in time (a big map on a busy machine: gm_boreas, 2026-12-13): close that server by its pid and go again
                        self.close_new_servers()

                        raise ServerLost("instances_launch: %s" % e)
                    else:
                        raise MapFail("instances_launch: %s" % e)

                time.sleep(self.ctx.launch_gap)

            if isinstance(r, dict) and r.get("_relay_lost"):
                r = {"instances": [r["_found"]]}

            inst = (r.get("instances") or [{}])[0]

            if not inst.get("pid"):
                raise MapFail("instances_launch gave no instance: %s" % json.dumps(r)[:300])

            self.server = {"instance": inst["instance"], "pid": inst["pid"], "port": inst.get("port"), "maps": 0, "gen": self.ctx.hub.generation}
            self.ctx.own_pids.add(inst["pid"])
            self.state(pid=inst["pid"], instance=inst["instance"], port=inst.get("port"), launched=iso())
            how = "launch"
        else:
            try:
                self.call("map_load", {"map": name, "timeout_s": 300}, 330)
            except BridgeError as e:
                if e.code in CRASH_CODES:
                    raise ServerLost("map_load: %s" % e)

                if e.code == "relay_lost":
                    self.verify_map(name)
                else:
                    raise MapFail("map_load failed: %s" % e)

            how = "map_load"

        self.server["maps"] += 1
        self.state(map=name, loaded=iso())

        try:
            self.call("bots_add", {"n": 1}, 60)
        except BridgeError as e:
            if e.code == "relay_lost":
                pass
            elif e.code in CRASH_CODES:
                raise ServerLost("bots_add: %s" % e)

            log("worker%d: bots_add: %s (the job runs without a bot)" % (self.idx, e.message[:100]))

        return how, time.time() - t0

    def prepare_server(self):
        """Right after a map is loaded, before the job: (1) `navmeshng_navboot 0` through a GUARDED call (the boot check that regenerates a map at load is another agent's convar: a server that does
        not have it answers not_found and that is fine); (2) every release option is read, put back to its default (or to the --option value) when an ARCHIVED value left by another
        session's test differs (the servers share one config), and READ BACK: a value that does not stick fails the map, a mesh made with a stale option would not be the release's.
        Returns {navboot, options, reverted, missing} for the ledger."""
        c = self.ctx
        info = {"navboot": None, "options": {}, "reverted": [], "missing": []}

        for cv, key in (("navmeshng_navboot", "navboot"), ("navmeshng_navboot_server_only", "navboot_server_only")):
            try:
                self.call("convar_set", {"name": cv, "value": "0"}, 30)
                info[key] = "0"
            except BridgeError as e:
                if e.code in CRASH_CODES:
                    raise ServerLost("convar_set %s: %s" % (cv, e))

                info[key] = "missing" if e.code == "not_found" else "error: %s" % e.message[:100]

        names = list(RELEASE_OPTIONS) + [n for n in c.options if n not in RELEASE_OPTIONS]

        for name in names:
            try:
                g = self.call("convar_get", {"name": name}, 30)
            except BridgeError as e:
                if e.code in CRASH_CODES:
                    raise ServerLost("convar_get %s: %s" % (name, e))

                if e.code == "not_found":
                    info["missing"].append(name)

                    continue

                raise MapFail("convar_get %s: %s" % (name, e))

            want = str(c.options.get(name, g.get("default")))
            got = str(g.get("value"))

            if not same_value(got, want):
                try:
                    self.call("convar_set", {"name": name, "value": want}, 30)
                    got2 = str(self.call("convar_get", {"name": name}, 30).get("value"))
                except BridgeError as e:
                    if e.code in CRASH_CODES:
                        raise ServerLost("convar_set %s: %s" % (name, e))

                    raise MapFail("convar_set %s: %s" % (name, e))

                if not same_value(got2, want):
                    raise MapFail("option %s will not take its value: wanted %s, reads %s (it was %s)" % (name, want, got2, got))

                info["reverted"].append({"name": name, "was": got, "now": got2})
                got = got2

            info["options"][name] = got

        return info

    def close_new_servers(self):
        """After a launch that answered launch_incomplete: every server of this owner whose pid the farm does not know belongs to that launch (launches are serialised by the hub's lock): closed by pid."""
        try:
            inst = self.ctx.hub.call("instances_list", {"owner": self.ctx.owner}, 30).get("instances", [])
        except BridgeError:
            return

        for i in inst:
            pid = i.get("pid")

            if pid and pid not in self.ctx.own_pids and i.get("state") in ("running", "unresponsive", "loading"):
                try:
                    self.ctx.hub.call("instances_close", {"pids": [pid]}, 60)
                except Exception:
                    pass

                if self.ctx.sys.pid_alive(pid):
                    self.ctx.sys.kill(pid)

    def verify_launch(self, wait=90):
        """After a launch whose answer was lost with the relay: the server of this owner whose pid we do not know yet is ours (launches are serialised by the hub's launch lock)."""
        t0 = time.time()

        while time.time() - t0 < wait:
            try:
                inst = self.ctx.hub.call("instances_list", {"owner": self.ctx.owner}, 30).get("instances", [])
            except BridgeError:
                inst = []

            for i in inst:
                if i.get("pid") and i["pid"] not in self.ctx.own_pids and i.get("state") in ("running", "unresponsive") and not i.get("loading"):
                    return {"instance": i["id"], "pid": i["pid"], "port": i.get("port")}

            time.sleep(3)

        return None

    def verify_map(self, name, wait=180):
        """After a map_load whose answer was lost with the relay: `status` until the server is on the map and no longer loading."""
        t0 = time.time()

        while time.time() - t0 < wait:
            try:
                st = self.call("status", {"fields": ["map", "loading"]}, 30)

                if st.get("map") == name and not st.get("loading"):
                    return
            except BridgeError as e:
                if e.code in CRASH_CODES:
                    raise ServerLost("status after a lost map_load: %s" % e)

            time.sleep(3)

        raise ServerLost("map_load answer lost with the relay and the server never reached %s" % name)

    def start_job(self, args):
        """lua_job async; when the answer is lost with the relay, the job list of the server tells whether it started (one job at a time per server)."""
        req = {"path": self.ctx.job_path, "clock": "game", "async": True, "timeout_s": 3600, "args": args, "slice_ms": self.ctx.slice_ms}

        for attempt in range(3):
            try:
                return self.call("lua_job", req, 120).get("job_id")
            except BridgeError as e:
                if e.code != "relay_lost":
                    raise

                time.sleep(5)
                jobs = self.call("lua_job_status", {}, 60).get("jobs") or []

                if jobs:
                    return jobs[-1]["id"]

        raise MapFail("lua_job could not be started (relay lost three times)")

    def run_job(self, args):
        """lua_job async + lua_job_status polls: the farm's own wall limit and process memory guard, the job's result or a lost server."""
        c = self.ctx
        jid = self.start_job(args)

        if not jid:
            raise MapFail("lua_job gave no job id")

        t0 = time.time()
        peak = 0
        pid = self.server["pid"]

        while True:
            if c.stop.is_set():
                try:
                    self.call("lua_job_cancel", {"id": jid}, 20)
                except Exception:
                    pass

                raise Interrupted()

            rss = c.sys.proc_mem_mb(pid)

            if rss:
                peak = max(peak, rss)

                if rss > c.mem_cap_mb:
                    c.sys.kill(pid)
                    raise ServerLost("the server's memory (%d MB) went over the cap (%d MB): killed by pid %d" % (rss, c.mem_cap_mb, pid))

            if time.time() - t0 > c.map_timeout:
                c.sys.kill(pid)
                raise ServerLost("no end after %d s (--map-timeout): killed by pid %d" % (c.map_timeout, pid))

            if not c.sys.pid_alive(pid):
                raise ServerLost("the server process %d is gone" % pid)

            try:
                st = self.call("lua_job_status", {"id": jid, "wait_s": c.poll_s}, c.poll_s + 60)
            except BridgeError as e:
                if e.code in CRASH_CODES:
                    raise ServerLost("lua_job_status: %s" % e)

                if e.code == "main_thread_timeout":
                    # the server is busy (a huge map, a long frame), not lost: ask again; --map-timeout and the process check above still end a real hang
                    continue

                raise MapFail("lua_job_status: %s" % e)

            if st.get("state") == "running":
                pr = farm_ui.parse_job_progress(st)

                if pr:
                    kw = {"phase": farm_ui.stage_phase(pr["stage"])}

                    for k in ("sub", "pct", "cells", "areas"):
                        if pr[k] is not None:
                            kw[k] = pr[k]

                    if kw["phase"] != "generating":
                        kw["pct"] = 100

                    self.ui(**kw)

                continue

            if "values" in st and st["values"]:
                return st["values"][0], peak, time.time() - t0

            raise MapFail("the job ended with no result: %s" % json.dumps(st)[:300])

    # -- one map ---------------------------------------------------------------------------------------------------------------------------------
    def process(self, item):
        c, led = self.ctx, self.ctx.ledger
        entry, bsp = item["entry"], item["bsp"]
        mid = entry["id"]
        real = item["name"]
        name = "farm%d_%s" % (self.idx, safe_name(mid if str(mid).isdigit() else real, 36))
        rec = led.get(mid)
        attempts = rec.get("attempts", 0) + 1
        t_start = time.time()
        timings = dict(rec.get("timings") or {})
        timings["wait_s"] = item.get("wait_s", 0.0)
        led.update(mid, status="running", worker=self.idx, attempts=attempts, started=iso(), map_file=name, error=None)
        self.ui(map=real, phase="merging")
        dst_bsp = os.path.join(self.maps_dir(), name + ".bsp")
        dst_nav = os.path.join(self.maps_dir(), name + ".nav")
        outcome = "failed"

        try:
            self.sweep()
            res_info = None

            if item.get("tree") and os.path.isdir(item["tree"]):
                # the map's resources go into the server's folder LIVE (models, materials, sound, particles... never over a file that is there; Lua, configs and binaries are left out)
                # and its own maps/*.nav is put aside, never merged: it would shadow the mesh this farm generates (the data point of the load-order question)
                # the plan (what to copy, the .nav's hash) was made by the pre-unzip stage; each file is placed atomically, so several workers may merge at the same time
                m = apply_merge(item.get("merge_plan") or plan_merge(item["tree"], c.allow_map_lua), os.path.join(c.server_dir, "garrysmod"), nav_dir=os.path.join(c.out_dir, "map_navs"),
                                overwrite=c.overwrite_resources) if not c.no_resources else {"added": [], "conflicts": [], "replaced": [], "same": 0, "excluded": {}, "nav": [], "unsafe": 0, "bytes": 0}
                listing = os.path.join(c.out_dir, "resources", "%s.txt" % safe_name(mid))
                os.makedirs(os.path.dirname(listing), exist_ok=True)
                atomic_write(listing, "".join(r + "\n" for r in m["added"]))
                res_info = {"added": len(m["added"]), "bytes": m["bytes"], "list": os.path.relpath(listing, c.out_dir).replace("\\", "/"), "same": m["same"], "conflicts": len(m["conflicts"]),
                            "conflict_files": m["conflicts"][:100], "replaced": len(m["replaced"]), "excluded": m["excluded"], "unsafe": m["unsafe"], "merged": not c.no_resources}
                led.update(mid, resources=res_info, map_ships_nav=bool(m["nav"]), map_nav=m["nav"] or None)

                if m["nav"]:
                    log("worker%d: %s ships its own .nav (%s, %d bytes): put aside, not merged" % (self.idx, real, m["nav"][0]["file"], m["nav"][0]["bytes"]))

                if m["conflicts"]:
                    log("worker%d: %s: %d resource files already exist with another size (kept%s)" % (self.idx, real, len(m["conflicts"]), ", replaced" if c.overwrite_resources else ""))

            tmp = dst_bsp + ".part"
            shutil.copyfile(bsp, tmp)
            os.replace(tmp, dst_bsp)
            self.ui(phase="loading")
            how, load_s = self.load(name)
            timings["load_s"] = round(load_s, 1)
            log("worker%d: %s loaded as %s (%s, %.0f s)" % (self.idx, real, name, how, load_s))
            prep = self.prepare_server()
            led.update(mid, server_prep=prep)

            if prep["reverted"]:
                log("worker%d: reverted stale options %s" % (self.idx, ", ".join("%s %s->%s" % (r["name"], r["was"], r["now"]) for r in prep["reverted"])))

            args = {"label": real, "max_seconds": c.gen_timeout, "mem_cap_mb": c.lua_mem_cap_mb, "lint": not c.no_lint, "options": c.options}
            self.ui(phase="generating", sub=None, pct=0)
            res, rss_peak, job_s = self.run_job(args)
            self.ui(phase="saving", pct=100, areas=res.get("areas") or (res.get("gen") or {}).get("areas"))
            timings["job_s"] = round(job_s, 1)

            try:
                errs = self.call("errors_since", {"group_by": "message", "limit": 10, "since_map_load": True}, 60)
                lua_errors = [{"message": str(g.get("message"))[:240], "count": g.get("count"), "source": g.get("source")} for g in errs.get("groups", [])]
            except BridgeError:
                lua_errors = None

            expected = c.gen_version
            note = None

            if expected and res.get("gen_version") and res["gen_version"] != expected:
                note = "the server ran GEN_VERSION %s, the worktree says %s: stale mount" % (res["gen_version"], expected)

            self.server["rss_last"] = rss_peak
            update = {"result": res, "rss_peak_mb": rss_peak, "lua_errors": lua_errors, "prefilter": item.get("prefilter"), "title": entry.get("title"), "map_name": real,
                      "had_nav_in_source": item.get("had_nav"), "stale_options": res.get("stale"), "gma": item.get("gma")}

            if note:
                update["warning"] = note

            if not res.get("ok"):
                timings["total_s"] = round(time.time() - t_start, 1)
                led.update(mid, status="failed", error="%s: %s" % (res.get("stage"), res.get("error")), timings=timings, finished=iso(), **update)
                self.close_server("job failed")  # a generation that timed out or hit the cap may still be running: a clean server for the next map
                outcome = "failed"

                return outcome

            nav_src = os.path.join(c.server_dir, "garrysmod", (res.get("nav") or {}).get("path", "maps/%s.nav" % name).replace("/", os.sep))

            if not os.path.exists(nav_src):
                raise MapFail("the job says it saved %s but the file is not there" % nav_src)

            sha = sha256_file(nav_src)
            size = os.path.getsize(nav_src)

            if res["nav"].get("sha256") and res["nav"]["sha256"] != sha:
                raise MapFail("the .nav on disk (%s) differs from the one the game saved (%s)" % (sha[:12], res["nav"]["sha256"][:12]))

            final_name = self.final_name(real, mid)
            out_nav = os.path.join(c.out_dir, "maps", final_name + ".nav")
            tmp = out_nav + ".part"
            os.makedirs(os.path.dirname(out_nav), exist_ok=True)
            shutil.copyfile(nav_src, tmp)
            os.replace(tmp, out_nav)
            entry_m = (res.get("manifest_entry") or {}).get("entry") or {}
            why = shipping_verdict(res, c.thresholds)
            farm_hash = (item.get("prefilter") or {}).get("geometry_hash")
            game_hash = entry_m.get("hash") or res.get("map_hash")

            if game_hash and farm_hash and game_hash == farm_hash:
                update["hash_check"] = "match"
            elif game_hash and farm_hash:
                update["hash_check"] = "MISMATCH: the game's hash %s, the farm's own hash of the bsp %s" % (game_hash[:16], farm_hash[:16])
                update["warning"] = (update.get("warning", "") + " " if update.get("warning") else "") + "hash: " + update["hash_check"]
                why.append("the map hash the game wrote is not the one the farm computes from the bsp file (%s / %s)" % (game_hash[:12], farm_hash[:12]))
            else:
                update["hash_check"] = "farm only" if farm_hash else "game only"

            timings["total_s"] = round(time.time() - t_start, 1)
            led.update(mid, status="done", finished=iso(), timings=timings, nav={"file": "maps/%s.nav" % final_name, "bytes": size, "sha256": sha}, map_name=final_name,
                       manifest_entry=entry_m, manifest_stub=(res.get("manifest_entry") or {}).get("stub"), not_shipped=bool(why), not_shipped_reasons=why, error=None, **{k: v for k, v in update.items() if k != "map_name"})
            outcome = "done"
            self.server["maps_ok"] = self.server.get("maps_ok", 0) + 1

            return outcome
        except FarmFatal as e:
            led.update(mid, status="pending", note="farm stopped: %s" % e, finished=iso())
            c.fatal = str(e)
            c.stop.set()
            self.close_server("fatal")
            outcome = "interrupted"

            raise Interrupted()
        except Interrupted:
            led.update(mid, status="pending", note="interrupted by Ctrl-C", finished=iso())
            outcome = "interrupted"
            self.close_server("interrupted")

            raise
        except (ServerLost, MapFail) as e:
            timings["total_s"] = round(time.time() - t_start, 1)
            lost = isinstance(e, ServerLost)
            self.close_server("lost: %s" % e if lost else "map failure")
            again = lost and attempts < c.max_attempts

            if again:
                led.update(mid, status="pending", error=str(e), timings=timings, note="server lost; tried again on a fresh server (attempt %d of %d)" % (attempts, c.max_attempts))
                c.requeue.put(item)
                outcome = "requeued"
            else:
                led.update(mid, status="failed", error=("server lost: " if lost else "") + str(e), timings=timings, finished=iso(), map_name=real, title=entry.get("title"), prefilter=item.get("prefilter"))
                outcome = "failed"

            return outcome
        except Exception as e:
            timings["total_s"] = round(time.time() - t_start, 1)
            led.update(mid, status="failed", error="farm bug: %s" % "".join(traceback.format_exception_only(type(e), e)).strip(), trace=traceback.format_exc()[-1500:], timings=timings, finished=iso(), map_name=real)
            self.close_server("exception")

            return "failed"
        finally:
            # the unique files of this map: its bsp copy, the .nav and whatever the game's writers left under data/ named after it (all carry `name`, no other map's)
            self.discard(dst_nav)
            self.discard(dst_bsp)  # a server that still has the map open refuses: it stays in `leftovers` and is deleted after the next load or at the close

            for p in glob.glob(os.path.join(self.data_dir(), name + "*")) + glob.glob(os.path.join(self.data_dir(), "*", name + "*")):
                self.discard(p)

            if outcome in ("done", "failed") and not c.keep_queue:
                remove_quiet(item.get("dir") or os.path.dirname(bsp))  # the .gma, the unzipped tree and the bsp of this map

            self.ui(map=None, phase="waiting")

    def final_name(self, real, mid):
        """The .nav's file name in the output: the map's own name; two different Workshop items that carry the same map name get `<name>__<id>`."""
        with self.ctx.names_lock:
            owner = self.ctx.names.get(real)

            if owner is None or owner == str(mid):
                self.ctx.names[real] = str(mid)

                return real

            return "%s__%s" % (real, mid)

    def next_item(self, timeout=1.0):
        """The next map for this worker: a map put back after a lost server first, else the next READY map (already unzipped, pre-filtered, merge planned: no waiting when one exists). None
        when nothing came in `timeout`; the console says the worker waits on the downloader. `wait_s` is the time the worker spent without a map."""
        c = self.ctx

        try:
            item = c.requeue.get_nowait()
        except queue.Empty:
            item = take_ready(c, 0.0)

        if item is None:
            if self.idle_since is None:
                self.idle_since = time.time()

            self.ui(map=None, phase="waiting")
            item = take_ready(c, timeout)

        if item is not None:
            item["wait_s"] = round(time.time() - self.idle_since, 2) if self.idle_since else 0.0
            self.idle_since = None

        return item

    def run(self):
        c = self.ctx

        try:
            while not c.stop.is_set():
                item = self.next_item(1.0)

                if item is None:
                    if c.fetch_done.is_set() and c.ready.empty() and c.requeue.empty():
                        break

                    continue

                try:
                    self.process(item)
                except Interrupted:
                    break
        finally:
            self.ui(map=None, phase="waiting")
            self.close_server("worker end")
            self.sweep()


def staged_dir(staged):
    """The queue folder of a staged map (the Steam source's own `dir`, or the folder of a copied .bsp)."""
    return staged.get("dir") or os.path.dirname(staged["bsp"])


class Fetcher(threading.Thread):
    """The ONE downloader (stage 1): walks the todo list in order and downloads each map (steamcmd outside the game, or a plain copy), at most `--prefetch` finished downloads ahead of the
    workers (a place of the window is taken here and given back when a worker takes the map, or when the map is skipped). It never unzips: the downloaded maps go to the unzip stage."""

    def __init__(self, ctx, todo, source):
        threading.Thread.__init__(self, name="fetcher", daemon=True)
        self.ctx, self.todo, self.source = ctx, todo, source

    def run(self):
        c = self.ctx

        try:
            for order, entry in enumerate(self.todo):
                if c.stop.is_set():
                    break

                mid = entry["id"]
                c.ui.downloader("waiting for the prefetch window (%d ahead)" % c.prefetch)

                while not c.prefetch_sem.acquire(timeout=0.5):
                    if c.stop.is_set():
                        break

                if c.stop.is_set():
                    c.prefetch_sem.release()

                    break

                while c.sys.disk_free_gb(c.data_dir) < c.min_free_gb and not c.stop.is_set():
                    log("fetcher: less than %d GB free, waiting" % c.min_free_gb)
                    c.ui.downloader("waiting for disk space (%d GB free needed)" % c.min_free_gb)
                    time.sleep(30)

                c.ledger.update(mid, status="fetching", title=entry.get("title"), map_name=entry.get("name") or mid, file_size=entry.get("file_size"))
                c.ui.downloader("downloading", mid)
                t0 = time.time()

                try:
                    staged = self.source.download(entry, c.queue_dir)
                except Skip as e:
                    c.prefetch_sem.release()
                    c.ledger.update(mid, status="skipped", reason="fetch: %s" % e, finished=iso(), timings={"fetch_s": round(time.time() - t0, 1)})
                    log("fetcher: %s skipped: %s" % (mid, e))

                    continue
                except Exception as e:
                    c.prefetch_sem.release()
                    c.ledger.update(mid, status="skipped", reason="fetch error: %s" % e, finished=iso())
                    log("fetcher: %s fetch error: %s" % (mid, e))

                    continue

                c.unzip_q.put((order, entry, staged, round(time.time() - t0, 1)))
        finally:
            c.ui.downloader("done")

            for _ in range(c.unzip_threads):
                c.unzip_q.put(None)


class Unzipper(threading.Thread):
    """Stage 2, a small pool (`--unzip-threads`): extracts a downloaded addon (fastgmad, then gmad.exe, then the Python reader), then does everything that needs no game: the BSP header and
    lump check, the map hash (Python, NavSnap's algorithm), the offline error-model pre-filter, the planned resource merge. The map goes to the ready queue, where a worker takes it."""

    def __init__(self, ctx, source, idx):
        threading.Thread.__init__(self, name="unzip%d" % idx, daemon=True)
        self.ctx, self.source = ctx, source

    def run(self):
        c = self.ctx

        try:
            while not c.stop.is_set():
                try:
                    job = c.unzip_q.get(timeout=1.0)
                except queue.Empty:
                    continue

                if job is None:
                    break

                with c.pipe_lock:
                    c.unzip_busy += 1
                    c.ui.unzipping(c.unzip_busy)

                try:
                    self.handle(job)
                finally:
                    with c.pipe_lock:
                        c.unzip_busy -= 1
                        c.ui.unzipping(c.unzip_busy)
        finally:
            with c.pipe_lock:
                c.unzippers_left -= 1

                if c.unzippers_left <= 0:
                    c.fetch_done.set()  # nothing more will reach the ready queue

    def handle(self, job):
        c = self.ctx
        order, entry, staged, fetch_s = job
        mid = entry["id"]
        t1 = time.time()

        try:
            info = self.source.unzip(staged)
        except Skip as e:
            c.prefetch_sem.release()
            remove_quiet(staged_dir(staged))
            c.ledger.update(mid, status="skipped", reason="fetch: %s" % e, finished=iso(), timings={"fetch_s": fetch_s})
            log("unzip: %s skipped: %s" % (mid, e))

            return
        except Exception as e:
            c.prefetch_sem.release()
            remove_quiet(staged_dir(staged))
            c.ledger.update(mid, status="skipped", reason="fetch error: %s" % e, finished=iso())
            log("unzip: %s fetch error: %s" % (mid, e))

            return

        unzip_s = round(time.time() - t1, 1)
        t2 = time.time()
        merged = bool(info.get("tree")) and not c.no_resources  # the map's models are merged into the servers' folder: they ARE there when the map loads
        pf = prefilter(info["bsp"], c.content, c.max_error_models, c.max_error_share, None if merged else info.get("gma_models"), info.get("gma_models") if merged else None)
        plan = None

        if pf.get("ok") and merged and info.get("tree") and os.path.isdir(info["tree"]):
            plan = plan_merge(info["tree"], c.allow_map_lua)

        pf_s = round(time.time() - t2, 1)
        timings = {"fetch_s": fetch_s, "unzip_s": unzip_s, "prefilter_s": pf_s}

        if not pf.get("ok"):
            c.prefetch_sem.release()
            c.ledger.update(mid, status="skipped", reason="prefilter: %s" % pf.get("reason"), prefilter=pf, map_name=info["name"], finished=iso(), timings=timings)
            log("unzip: %s (%s) skipped: %s" % (mid, info["name"], pf.get("reason")))
            remove_quiet(staged_dir(staged))

            return

        if info.get("gma"):
            pf["gma_models_available"] = len(info.get("gma_models") or ())

        c.ledger.update(mid, status="fetched", prefilter=pf, map_name=info["name"], had_nav_in_source=info.get("had_nav"), gma=info.get("gma"), timings=timings, bsp_size=os.path.getsize(info["bsp"]),
                        merge_plan={"files": len(plan["files"]), "bytes": plan["bytes"], "excluded": plan["excluded"], "nav": len(plan["nav"])} if plan else None)
        c.ready.put((order, {"entry": entry, "bsp": info["bsp"], "tree": info.get("tree"), "name": info["name"], "prefilter": pf, "had_nav": info.get("had_nav"), "gma": info.get("gma"), "merge_plan": plan,
                              "dir": staged_dir(staged)}))


def start_pipeline(c, todo, source):
    """Starts the downloader and the unzip pool; returns their threads (the workers are started by the caller)."""
    c.unzippers_left = c.unzip_threads
    ths = [Fetcher(c, todo, source)] + [Unzipper(c, source, i + 1) for i in range(c.unzip_threads)]

    for t in ths:
        t.start()

    return ths


def take_ready(c, timeout=1.0):
    """The next ready map (the lowest position in the list, so the order never depends on which unzip thread finished first), or None after `timeout`. A taken map gives its place back to
    the downloader's prefetch window."""
    try:
        _order, item = c.ready.get(timeout=timeout)
    except queue.Empty:
        return None

    c.prefetch_sem.release()

    return item


def default_workers(sys_, cap=8, others=0):
    """About 2 GB per worker (a generation peaks near 1.5 GB of Lua plus the engine's), at most half the cores, at most 8 clients on the machine in all (the owner's rule)."""
    free = sys_.free_ram_mb()
    n = min(max(1, int(free // 2048)), max(1, (os.cpu_count() or 2) // 2), max(1, cap - others))

    return max(1, n)


def reference_hashes(server_dir):
    out = {}

    for n in REFERENCE_NAVS:
        p = os.path.join(server_dir, "garrysmod", "maps", n)
        out[n] = sha256_file(p) if os.path.exists(p) else None

    return out


def build_ctx(a, sys_=None, hub=None):
    sys_ = sys_ or RealSys()
    resolve_paths(a, sys_)
    out_dir = os.path.abspath(a.out)
    data_dir = os.path.abspath(a.data)
    os.makedirs(out_dir, exist_ok=True)
    os.makedirs(data_dir, exist_ok=True)
    gv = None
    p = os.path.join(a.worktree, "nav", "lua", "navmeshng", "sv_navprep.lua")

    if os.path.exists(p):
        m = re.search(r"NP\.GEN_VERSION\s*=\s*(\d+)", open(p, encoding="utf-8").read())
        gv = int(m.group(1)) if m else None

    c = Ctx(sys=sys_, hub=hub, out_dir=out_dir, data_dir=data_dir, queue_dir=os.path.join(data_dir, "queue"), server_dir=os.path.abspath(a.server_dir), owner=a.owner,
            ledger=Ledger(os.path.join(out_dir, "farm_ledger.json")), stop=threading.Event(), fetch_done=threading.Event(), ready=queue.PriorityQueue(), unzip_q=queue.Queue(), prefetch=max(1, a.prefetch), prefetch_sem=threading.Semaphore(max(1, a.prefetch)), unzip_threads=max(1, a.unzip_threads), unzippers_left=0,
            unzip_busy=0, pipe_lock=threading.Lock(), ui=farm_ui.NullUI(), total=0,
            requeue=queue.Queue(), state_lock=threading.Lock(), workers_state={}, workers_file=os.path.join(out_dir, "workers.json"), own_pids=set(), names={}, names_lock=threading.Lock(),
            mount=os.path.join(out_dir, "mount"), poll_s=a.poll, recycle_after=a.recycle_after, min_free_mb=a.min_free_mb, min_free_gb=a.min_free_gb, mem_cap_mb=a.mem_cap_mb,
            lua_mem_cap_mb=a.lua_mem_cap_mb, map_timeout=a.map_timeout, gen_timeout=a.gen_timeout, max_attempts=a.max_attempts, launch_gap=a.launch_gap, slice_ms=a.slice_ms, no_lint=a.no_lint,
            options={kv.split("=", 1)[0]: kv.split("=", 1)[1] for kv in a.option}, thresholds={"min_areas": a.min_areas, "min_biggest": a.min_biggest, "min_reach": a.min_reach,
                                                                                               "max_isolated": a.max_isolated, "max_defect_share": a.max_defect_share},
            max_error_models=a.max_error_models, max_error_share=a.max_error_share, keep_queue=False, no_resources=a.no_resources, allow_map_lua=a.allow_map_lua, overwrite_resources=a.overwrite_resources, recycle_rss_mb=a.recycle_rss_mb, reference_rechecks=3, reference_wait=a.reference_wait, gen_version=gv, content=None, fatal=None)
    c.job_path = os.path.join(c.mount, "tools", "navmesh", "farm_job.lua")

    return c


def build_mount(a, c):
    """The merged addon folder the servers mount (lua/ + lua/ of the worktree, tools/ copied next to it)."""
    sys.path.insert(0, HERE)
    import merged_mount

    merged_mount.build(os.path.abspath(a.worktree), c.mount)
    dst = os.path.join(c.mount, "tools", "navmesh")
    os.makedirs(dst, exist_ok=True)

    for f in glob.glob(os.path.join(a.worktree, "tools", "navmesh", "*.lua")):
        shutil.copyfile(f, os.path.join(dst, os.path.basename(f)))

    return c.mount


def run_farm(a, ctx=None, source=None, entries=None, hub=None, sys_=None):
    c = ctx or build_ctx(a, sys_, hub)
    led = c.ledger
    c.hub = c.hub or hub or Hub()

    if source is None:
        if a.source.startswith("local:"):
            source = LocalSource(a.source[6:])
        else:
            source = SteamSource(a.steamcmd, os.path.join(c.data_dir, "steam"), a.max_size_mb, a.fetch_timeout, a.keep_downloads, gmad=find_gmad(a.gmad), fastgmad=find_fastgmad(a.fastgmad))

    if entries is None:
        if isinstance(source, LocalSource):
            entries = source.list(set(a.maps.split(",")) if a.maps else None)
        else:
            doc = json.load(open(a.list, encoding="utf-8"))
            entries = doc["maps"] if isinstance(doc, dict) else doc

            for e in entries:
                e["id"] = str(e["id"])

            if a.maps:
                want = set(a.maps.split(","))
                entries = [e for e in entries if e["id"] in want]

    if a.limit:
        entries = entries[:a.limit]

    recovered = led.recover_interrupted()

    for rec in led.all():  # the names of the .nav files already shipped by an earlier run (two items with one map name keep their suffix)
        if rec.get("status") == "done" and rec.get("map_name"):
            c.names[rec["map_name"]] = str(rec["id"])

    todo = [e for e in entries if led.should_run(e["id"], a.max_attempts)]

    for e in entries:
        rec = led.get(e["id"])

        if not rec:
            led.update(e["id"], title=e.get("title"), map_name=e.get("name") or e["id"], status="pending")

    log("farm: %d maps in the list, %d to do (%d done or skipped before)%s" % (len(entries), len(todo), len(entries) - len(todo), (", %d interrupted records reset" % recovered) if recovered else ""))

    if not todo:
        write_outputs(c, entries)

        return 0

    if c.content is None:
        c.content = ContentIndex.build(c.server_dir, os.path.join(c.data_dir, "content_models.txt"))
        log("farm: %d models in the server's content (%d sources)" % (len(c.content.models), len(c.content.sources)))

    others = 0

    try:
        inst = c.hub.call("instances_list", {}, 30).get("instances", [])
        others = sum(1 for i in inst if i.get("state") in ("running", "unresponsive", "hung") and i.get("owner") != c.owner)
    except BridgeError as e:
        log("farm: instances_list: %s" % e)

    n = a.workers or default_workers(c.sys, others=others)
    n = max(1, min(n, len(todo)))
    log("farm: %d workers (free memory %d MB, %d servers of others running, cap 8 on the machine)" % (n, c.sys.free_ram_mb(), others))
    ch = getattr(a, "work_choice", None)

    if ch:
        log("farm: work folder %s (%s)" % (ch["path"], ch["why"]))
    else:
        log("farm: files: out %s, data %s (steam folder, queue, caches)" % (c.out_dir, c.data_dir))

    warn = server_disk_warning(c.sys, c.server_dir)

    if warn:
        log("farm: WARNING: " + warn)

    stale = [d for d in glob.glob(os.path.join(c.queue_dir, "*")) if os.path.isdir(d)]

    for d in stale:  # staged folders of a run that did not finish: their records went back to pending, the maps are downloaded again
        remove_quiet(d)

    if stale:
        log("farm: %d staged folders of an earlier run removed from %s" % (len(stale), c.queue_dir))

    ids = {str(e["id"]) for e in entries}
    mode = "plain" if getattr(a, "no_bars", False) else getattr(a, "bars", "auto")
    ui, used, why = farm_ui.make_ui(mode, n, len(entries), out=sys.stdout, counts_fn=lambda: led.counts(ids), ready_fn=c.ready.qsize, free_fn=lambda: c.sys.disk_free_gb(c.data_dir), prefetch=c.prefetch)
    c.ui = ui
    led.on_final = lambda _mid, _st: ui.finished()
    log("farm: console %s (%s); prefetch %d, %d unzip threads, one downloader" % (used, why, c.prefetch, c.unzip_threads))

    if not getattr(a, "no_mount", False):
        build_mount(a, c)

    before = reference_hashes(c.server_dir)
    workers = [Worker(i + 1, c) for i in range(n)]
    ui.baseline()
    pipeline = start_pipeline(c, todo, source)
    t0 = time.time()
    LOG_SINK[0] = ui.write if used == "tqdm" else None
    ui.start()

    for w in workers:
        w.start()
        time.sleep(0.2)

    try:
        last = 0

        while any(w.is_alive() for w in workers):
            time.sleep(1)

            if time.time() - last > a.status_every and not ui.quiet:
                last = time.time()
                recs = [led.get(e["id"]) for e in entries]
                cnt = {}

                for r in recs:
                    cnt[r.get("status")] = cnt.get(r.get("status"), 0) + 1

                log("farm: %s | free RAM %d MB | %.0f min" % (", ".join("%s %d" % kv for kv in sorted(cnt.items())), c.sys.free_ram_mb(), (time.time() - t0) / 60))
    except KeyboardInterrupt:
        log("farm: Ctrl-C: stopping, closing the farm's own servers")
        c.stop.set()

    for w in workers:
        w.join(120)

    c.stop.set()

    for t in pipeline:
        t.join(30)

    ui.stop()
    LOG_SINK[0] = None
    led.on_final = None

    for pid in list(c.own_pids):  # a server a worker thread did not get to close
        if c.sys.pid_alive(pid):
            c.sys.kill(pid)

    after = reference_hashes(c.server_dir)
    rechecks = 0

    # the server folder is shared with other agents' tests, which save a mesh over these two files and put the owner's file back a few seconds later (seen once: a farm run found
    # gm_construct.nav different at the end and the right file again 14 s later, none of the farm's maps is named gm_construct): look again before calling it a change
    while after != before and rechecks < c.reference_rechecks:
        rechecks += 1
        log("farm: a reference .nav differs from the start of the run: looking again in %d s (%d of %d)" % (c.reference_wait, rechecks, c.reference_rechecks))
        time.sleep(c.reference_wait)
        after = reference_hashes(c.server_dir)

    guard_ok = before == after
    led.data["reference_navs"] = {"before": before, "after": after, "unchanged": guard_ok, "rechecks": rechecks, "expected": REFERENCE_NAVS, "match_expected": all(after.get(k) in (None, v) for k, v in REFERENCE_NAVS.items())}
    led.save()
    log("farm: reference .nav files %s" % ("unchanged" if guard_ok else "CHANGED!"))
    write_outputs(c, entries)
    recs = [led.get(e["id"]) for e in entries]

    if c.fatal:
        log("farm: STOPPED: %s" % c.fatal)

        return 2

    return 1 if any(r.get("status") == "failed" for r in recs) or not guard_ok else 0


def write_outputs(c, entries):
    recs = [c.ledger.get(e["id"]) for e in entries if c.ledger.get(e["id"])]
    ship = write_manifest(c.ledger, c.out_dir)
    rep = os.path.join(c.out_dir, "report_%s.md" % time.strftime("%Y-%m-%d"))
    atomic_write(rep, build_report(recs))
    log("farm: report %s, manifest with %d maps" % (rep, ship))


# ----------------------------------------------------------------------------------------------------------------------------------------------------
# Command line


def parser():
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0], formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("run", help="run the farm over a list of maps")
    r.add_argument("--source", default="workshop", help="workshop (default; needs --list) or local:<folder> of .bsp files")
    r.add_argument("--list", help="a list file (farm_data/maps_<date>.json from `list`, or a JSON list of {id, title, file_size})")
    r.add_argument("--maps", help="only these ids / map names (comma separated)")
    r.add_argument("--limit", type=int, default=0, help="only the first N of the list")
    r.add_argument("--workers", type=int, default=0, help="srcds workers; default from free RAM (about 2 GB each), half the cores, 8 on the machine in all")
    r.add_argument("--work-dir", default=None, help="the folder of the steamcmd download folder, the extraction queue and the farm's output; default: a `farm_work` folder on the fixed disk with the most free space (the choice and its numbers are printed at start)")
    r.add_argument("--out", default=None, help="the output (maps/, manifest.lua, ledger, report); default <work-dir>/farm_out")
    r.add_argument("--data", default=None, help="the steamcmd download folder, the queue (downloaded .gma, extracted folders), the content cache; default <work-dir>/farm_data")
    r.add_argument("--server-dir", default=DEFAULT_SERVER_DIR, help="the srcds folder (holds srcds_win64.exe and garrysmod/)")
    r.add_argument("--worktree", default=ROOT, help="the addon tree to mount (lua/ + lua/)")
    r.add_argument("--owner", default="navfarm", help="label of the farm's servers in the bridge")
    r.add_argument("--steamcmd", default=DEFAULT_STEAMCMD)
    r.add_argument("--reference-wait", type=int, default=20, help="seconds between two looks at the owner's reference .nav files when they differ at the end (other agents' tests put them back); 3 looks")
    r.add_argument("--no-resources", action="store_true", help="do not merge a Workshop map's models / materials / sound... into the servers' folder (then the map's own models count as missing in the pre-filter)")
    r.add_argument("--allow-map-lua", action="store_true", help="also merge lua/ and gamemodes/ (and .lua files) of a map addon: OFF, a Workshop map's autorun must not run in the farm's servers")
    r.add_argument("--overwrite-resources", action="store_true", help="replace a resource file that already exists with another size (default: keep it and list the conflict in the ledger)")
    r.add_argument("--recycle-rss-mb", type=int, default=4500, help="a server whose process memory is over this when a map ends is closed and relaunched for the next map (--mem-cap-mb is the hard limit during a map)")
    r.add_argument("--fastgmad", default=DEFAULT_FASTGMAD, help="fastgmad.exe (Rust, github.com/WilliamVenner/fastgmad), the first extractor of a downloaded .gma (env FASTGMAD_EXE when this file is missing)")
    r.add_argument("--gmad", default=DEFAULT_GMAD, help="gmad.exe of Garry's Mod, the second extractor (env GMAD_EXE when this file is missing); when both are missing or fail the pure-Python GMAD reader is used")
    r.add_argument("--max-size-mb", type=int, default=3000, help="skip a Workshop item bigger than this (3 GB by default; the work folder is on the disk with the most free space)")
    r.add_argument("--fetch-timeout", type=int, default=1800)
    r.add_argument("--keep-downloads", action="store_true")
    r.add_argument("--prefetch", "--ahead", dest="prefetch", type=int, default=12, help="finished downloads the single steamcmd downloader keeps ahead of the workers (it waits when this many are downloaded, being unzipped or ready; a worker taking a map opens a place)")
    r.add_argument("--unzip-threads", type=int, default=2, help="threads of the pre-unzip stage (extractor chain, BSP check, map hash, error-model pre-filter, planned resource merge), so that a worker never waits for an extraction")
    r.add_argument("--bars", choices=("auto", "tqdm", "plain"), default="auto", help="the console: tqdm bars (one per worker and a global one) when tqdm is installed and the output is a terminal (auto), forced (tqdm), or plain lines with ##progress lines")
    r.add_argument("--no-bars", action="store_true", help="same as --bars plain")
    r.add_argument("--max-error-models", type=int, default=40, help="skip a map with more error models than this: unique models named by the map (entities and static props) that neither the server nor the map's own pak has. Measured on the 46 maps of the local Workshop cache: 32 have 0, 9 have 1 to 30, 5 have 84 to 368: 40 skips those 5, the share limit also skips gm_blighthouse_pr (30 of 113)")
    r.add_argument("--max-error-share", type=float, default=0.25, help="... or when they are more than this share of its unique models (and at least 5)")
    r.add_argument("--recycle-after-n-maps", "--recycle-after", dest="recycle_after", type=int, default=25,
                   help="a server loads at most this many maps with map_load (NO relaunch between maps), then is closed and launched again (clean memory); 1 = a fresh server for every map. It is also relaunched after a crash, a hang, or over --recycle-rss-mb")
    r.add_argument("--map-timeout", type=int, default=2400, help="wall seconds a map may take on a server (load + generation + checks) before the farm kills that server by pid")
    r.add_argument("--gen-timeout", type=int, default=1800, help="REAL seconds the generation may take (checked by the job)")
    r.add_argument("--mem-cap-mb", type=int, default=7000, help="private memory of one srcds process; over it the farm kills that process")
    r.add_argument("--lua-mem-cap-mb", type=int, default=3500, help="Lua memory the job allows itself")
    r.add_argument("--min-free-mb", type=int, default=2500, help="a worker waits to launch a server while the machine has less free memory")
    r.add_argument("--min-free-gb", type=int, default=10, help="the downloader waits while the disk has less free space")
    r.add_argument("--max-attempts", type=int, default=2, help="tries per map when the server dies under it (a later run tries a failed map again until this count)")
    r.add_argument("--min-areas", type=int, default=20)
    r.add_argument("--min-biggest", type=float, default=0.5, help="the biggest connected piece must hold this share of the areas")
    r.add_argument("--min-reach", type=float, default=0.25, help="share of the areas reachable (directed links) from the areas under the spawns (measured: gm_construct 85 %%, gm_lakeview 76 %%, gm_flatgrass 6 %%)")
    r.add_argument("--max-isolated", type=float, default=0.10, help="areas with no link in or out, over all areas (measured: gm_construct 5.0 %%, gm_lakeview 0.2 %%, gm_flatgrass 0)")
    r.add_argument("--max-defect-share", type=float, default=0.05, help="lint defects over touching pairs")
    r.add_argument("--no-lint", action="store_true")
    r.add_argument("--option", action="append", default=[], help="a generator convar for the job, name=value (repeatable); default: the product's own values")
    r.add_argument("--poll", type=int, default=3, help="seconds of one lua_job_status wait: also how often a worker's bar learns the job's progress and the server's memory is sampled")
    r.add_argument("--slice-ms", type=int, default=8)
    r.add_argument("--launch-gap", type=float, default=2.0)
    r.add_argument("--status-every", type=int, default=30)
    r.add_argument("--no-mount", action="store_true", help="do not rebuild the merged mount (it must exist)")
    ls = sub.add_parser("list", help="the Workshop's most subscribed maps")
    ls.add_argument("--count", type=int, default=100)
    ls.add_argument("--sort", default="totaluniquesubscribers", help="browsesort: totaluniquesubscribers (all time), trend, mostrecent... (with trend, --days)")
    ls.add_argument("--days", type=int, default=None)
    ls.add_argument("--query", action="append", default=[], help="SORT[:DAYS], repeatable; with it, --sort/--days are not used. The owner's two: --query trend:365 --query totaluniquesubscribers:7")
    ls.add_argument("--min-subs", type=int, default=0, help="keep only maps with at least this many subscribers (lifetime); a query stops after a page where none reaches it")
    ls.add_argument("--max-pages", type=int, default=200, help="most pages (30 maps each) one query reads")
    ls.add_argument("--data", default=os.path.join(ROOT, "farm_data"))
    rp = sub.add_parser("report")
    rp.add_argument("--out", default=os.path.join(ROOT, "farm_out"))
    pf = sub.add_parser("prefilter")
    pf.add_argument("bsp")
    pf.add_argument("--server-dir", default=DEFAULT_SERVER_DIR)
    pf.add_argument("--data", default=os.path.join(ROOT, "farm_data"))
    sub.add_parser("bridge-tools")

    return p


def main(argv=None):
    a = parser().parse_args(argv)

    if a.cmd == "list":
        try:
            queries = [(q.split(":")[0], int(q.split(":")[1]) if ":" in q else None) for q in a.query] or None
            doc = list_workshop(a.count, a.sort, a.days, a.data, queries=queries, min_subs=a.min_subs, max_pages=a.max_pages)
        except ListError as e:
            print("list: %s" % e, file=sys.stderr)

            return 2

        print("%d maps saved in %s" % (doc["count"], os.path.join(a.data, "maps_%s.json" % doc["date"])))

        for m in doc["maps"][:10]:
            print("  %3d %s  %-40s %6.1f MB  %s subscribers" % (m["rank"], m["id"], m["title"][:40], m["file_size"] / 1e6, m.get("lifetime_subscriptions")))

        return 0

    if a.cmd == "report":
        led = Ledger(os.path.join(a.out, "farm_ledger.json"))
        txt = build_report(led.all())
        atomic_write(os.path.join(a.out, "report_%s.md" % time.strftime("%Y-%m-%d")), txt)
        print(txt)

        return 0

    if a.cmd == "prefilter":
        idx = ContentIndex.build(a.server_dir, os.path.join(a.data, "content_models.txt"))
        print("content: %d models from %d sources" % (len(idx.models), len(idx.sources)))
        print(json.dumps(prefilter(a.bsp, idx), indent=1))

        return 0

    if a.cmd == "bridge-tools":
        b = Bridge().start()

        for t in b.tools():
            print(t["name"], json.dumps(t.get("inputSchema", {}).get("required")), ",".join(sorted(t.get("inputSchema", {}).get("properties", {}))))

        b.close()

        return 0

    if a.source != "workshop" and not a.source.startswith("local:"):
        print("--source is workshop or local:<folder>", file=sys.stderr)

        return 2

    if a.source == "workshop" and not a.list:
        print("--source workshop needs --list <file> (python -I tools/farm.py list)", file=sys.stderr)

        return 2

    hub = Hub()

    try:
        return run_farm(a, hub=hub)
    finally:
        hub.close()


if __name__ == "__main__":
    sys.exit(main())
