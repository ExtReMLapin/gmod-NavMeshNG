"""HEADLESS NAVMESH BATCH (NavMeshNG research): generate .nav files for a list of maps on a DEDICATED SERVER
(srcds, Linux in WSL here), with no game client and nobody watching. It never touches the owner's game folder.

What it does:
  1. stages the pipeline addon (tools/pipeline/navgen_pipeline + copies of analyse.lua and navdump.lua under lua/navgen/) in
     --stage (a Windows folder), and links it into <server>/garrysmod/addons/navgen_pipeline (a symlink, removed at the end);
  2. backs up every <server>/garrysmod/maps/<map>.nav of the queue to <stage>/server_nav_backups/ (restored at the end, sha256 checked);
  3. writes <server>/garrysmod/data/navgen_pipeline/{queue.txt, config.json} (and clears an old state.json / done.txt);
  4. starts srcds_run_x64 (+sv_hibernate_think 1, +map <first map>) and waits for data/navgen_pipeline/done.txt (or --timeout);
  5. copies every generated maps/<map>.nav and the reports to --out, then restores the backups and removes the addon link.
The maps must already be on the server (stock maps, or a Workshop .gma copied into its addons/ folder, or +host_workshop_collection).

Usage (from Windows cmd/PowerShell; from Git Bash prefix MSYS_NO_PATHCONV=1, else /home/... is rewritten to C:/Program Files/Git/home/...):
  python -I navgen_batch.py --maps gm_flatgrass gm_construct --out <work>/navmesh-research/generated/wsl_run1 \
      --stage <work>/navmesh-research/pipeline_run --server /path/to/gmod-server --quicksave 2 --seeds starts --timeout 1800
Exit code 0 when every map has a report. Stop a stuck run with: wsl -d Ubuntu-22.04 -- pkill -f "[b]in/linux64/srcds.*-port 27019"
"""
import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
DISTRO = "Ubuntu-22.04"


def wsl(cmd, check=True, timeout=600):
    env = dict(os.environ, MSYS_NO_PATHCONV="1")
    r = subprocess.run(["wsl", "-d", DISTRO, "--", "bash", "-c", cmd], capture_output=True, text=True, env=env, timeout=timeout)
    if check and r.returncode != 0:
        raise RuntimeError("wsl failed: %s\n%s\n%s" % (cmd, r.stdout, r.stderr))
    return r.stdout


def winpath_to_wsl(p):
    p = os.path.abspath(p).replace("\\", "/")
    return "/mnt/%s%s" % (p[0].lower(), p[2:])


def sha(path):
    return hashlib.sha256(open(path, "rb").read()).hexdigest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--maps", nargs="+", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--stage", required=True)
    ap.add_argument("--server", default="/path/to/gmod-server")
    ap.add_argument("--quicksave", default="2")
    ap.add_argument("--seeds", default="starts")
    ap.add_argument("--pairs", type=int, default=0)
    ap.add_argument("--port", default="27019")
    ap.add_argument("--timeout", type=int, default=1800)
    ap.add_argument("--extra-seeds", default="", help="fg1: more seed points, 'x,y,z;x,y,z' (each snapped to the floor under it)")
    ap.add_argument("--grid", type=int, default=0, help="fg1: add a lattice of floor seeds every N u over the world bounds (0 = off)")
    ap.add_argument("--cvar", action="append", default=[], help="fg1: extra generation convar name=value (repeatable)")
    a = ap.parse_args()

    stage_addon = os.path.join(a.stage, "navgen_pipeline")
    if os.path.isdir(stage_addon):
        shutil.rmtree(stage_addon)
    shutil.copytree(os.path.join(HERE, "pipeline", "navgen_pipeline"), stage_addon)
    os.makedirs(os.path.join(stage_addon, "lua", "navgen"), exist_ok=True)
    for name in ("analyse.lua", "navdump.lua", "engineseeds_dev.lua"):
        shutil.copyfile(os.path.join(HERE, name), os.path.join(stage_addon, "lua", "navgen", name))
    # fg1: the lattice seeds (--grid) use the generator's world seam and the seed planner
    for name in ("sv_navgen.lua", "sv_engineseeds.lua"):
        shutil.copyfile(os.path.join(HERE, "..", "..", "lua", "navmeshng", "navgen", name), os.path.join(stage_addon, "lua", "navgen", name))
    backups = os.path.join(a.stage, "server_nav_backups")
    os.makedirs(backups, exist_ok=True)
    os.makedirs(a.out, exist_ok=True)
    gm = a.server + "/garrysmod"
    wb = winpath_to_wsl(backups)

    # 2. backups of the server's own .nav files
    saved = {}
    for m in a.maps:
        if wsl("test -f %s/maps/%s.nav && echo yes || echo no" % (gm, m)).strip() == "yes":
            wsl("cp -p %s/maps/%s.nav %s/%s.nav" % (gm, m, wb, m))
            saved[m] = sha(os.path.join(backups, m + ".nav"))
    print("backed up:", saved)

    # 1 + 3. link the addon, write the queue and the config
    wsl("ln -sfn %s %s/addons/navgen_pipeline" % (winpath_to_wsl(stage_addon), gm))
    wsl("mkdir -p %s/data/navgen_pipeline && rm -f %s/data/navgen_pipeline/state.json %s/data/navgen_pipeline/done.txt" % (gm, gm, gm))
    cfg = {"cvars": {"nav_quicksave": a.quicksave}, "seeds": a.seeds, "pairs": a.pairs, "quit_when_done": True}
    for kv in a.cvar:
        k, v = kv.split("=", 1)
        cfg["cvars"][k] = v
    if a.extra_seeds:
        cfg["extra_seeds"] = [[float(c) for c in pt.split(",")] for pt in a.extra_seeds.split(";") if pt.strip()]
    if a.grid:
        cfg["grid"] = a.grid
    open(os.path.join(a.stage, "queue.txt"), "w").write("\n".join(a.maps) + "\n")
    open(os.path.join(a.stage, "config.json"), "w").write(json.dumps(cfg))
    wsl("cp %s/queue.txt %s/config.json %s/data/navgen_pipeline/" % (winpath_to_wsl(a.stage), winpath_to_wsl(a.stage), gm))

    # 4. run the server
    t0 = time.time()
    log = "%s/navgen_console.log" % a.server
    srv = subprocess.Popen(["wsl", "-d", DISTRO, "--", "bash", "-c",
                            "cd %s && timeout %d ./srcds_run_x64 -console -norestart -port %s +maxplayers 1 +sv_lan 1 +sv_hibernate_think 1 "
                            "+gamemode sandbox +map %s > %s 2>&1" % (a.server, a.timeout, a.port, a.maps[0], log)],
                           env=dict(os.environ, MSYS_NO_PATHCONV="1"))
    done = False
    while time.time() - t0 < a.timeout:
        time.sleep(10)
        if wsl("test -f %s/data/navgen_pipeline/done.txt && echo yes || echo no" % gm).strip() == "yes":
            done = True
            break
        if srv.poll() is not None:
            break
    wall = time.time() - t0
    time.sleep(5)
    if srv.poll() is None:
        wsl('pkill -f "[b]in/linux64/srcds.*-port %s"; pkill -f "[s]rcds_run_x64.*-port %s"' % (a.port, a.port), check=False)
        srv.wait(timeout=60)

    # 5. collect, restore, unlink
    wo = winpath_to_wsl(a.out)
    for m in a.maps:
        wsl("cp -p %s/maps/%s.nav %s/%s.nav 2>/dev/null; cp %s/data/navgen_pipeline/%s*.json %s/ 2>/dev/null; cp %s/data/navmeshng_navmesh_research/%s_navdump.json* %s/ 2>/dev/null; true" % (gm, m, wo, m, gm, m, wo, gm, m, wo), check=False)
    wsl("cp %s/data/navgen_pipeline/state.json %s/data/navgen_pipeline/log.txt %s/ 2>/dev/null; cp %s %s/console.log; true" % (gm, gm, wo, log, wo), check=False)
    for m, h in saved.items():
        wsl("cp -p %s/%s.nav %s/maps/%s.nav" % (wb, m, gm, m))
        back = wsl("sha256sum %s/maps/%s.nav" % (gm, m)).split()[0]
        print("restored", m, "ok" if back == h else "SHA MISMATCH")
        if back != h:
            sys.exit("restore failed for " + m)
    for m in a.maps:
        if m not in saved:
            wsl("rm -f %s/maps/%s.nav" % (gm, m), check=False)
    wsl("rm -f %s/addons/navgen_pipeline" % gm, check=False)
    summary = {"maps": a.maps, "done": done, "wall_seconds": round(wall, 1), "config": cfg}
    open(os.path.join(a.out, "batch_summary.json"), "w").write(json.dumps(summary, indent=1))
    print(json.dumps(summary, indent=1))
    sys.exit(0 if done else 1)


if __name__ == "__main__":
    main()
