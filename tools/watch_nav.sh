#!/usr/bin/env bash
# Watches garrysmod/maps/<map>.nav during an in-game nav_generate (navmesh research): logs when the file appears or changes, waits until its
# size is stable for 3 s, copies it to <work>/navmesh-research/generated/<map>_<tag>.nav with its sha256, and writes a timing line to
# <work>/navmesh-research/logs/watch_<map>_<tag>.log. It never deletes or restores anything (the caller does).
# Usage: watch_nav.sh <map> <tag> [timeout_s=3600]
MAP="$1"; TAG="$2"; TIMEOUT="${3:-3600}"
F="D:/SteamLibrary/steamapps/common/GarrysMod/garrysmod/maps/$MAP.nav"
OUT="<work>/navmesh-research/generated/${MAP}_${TAG}.nav"
LOG="<work>/navmesh-research/logs/watch_${MAP}_${TAG}.log"
start=$(date +%s.%N)
before=$( [ -f "$F" ] && stat -c %Y "$F" || echo none )
echo "start $(date -Is) existing_mtime=$before" > "$LOG"
while true; do
  now=$(date +%s)
  if [ -f "$F" ] && [ "$(stat -c %Y "$F")" != "$before" ]; then
    s1=$(stat -c %s "$F"); sleep 3; s2=$(stat -c %s "$F")
    if [ "$s1" = "$s2" ]; then
      t=$(python -c "import sys;print(round(float(sys.argv[1])-float(sys.argv[2])-3,1))" "$(date +%s.%N)" "$start")
      cp "$F" "$OUT"; sha=$(sha256sum "$OUT" | cut -d' ' -f1); echo "$sha" > "$OUT.sha256"
      echo "saved after ${t}s size=$s2 sha256=$sha copy=$OUT $(date -Is)" | tee -a "$LOG"
      exit 0
    fi
  fi
  if [ $(( now - ${start%.*} )) -gt "$TIMEOUT" ]; then echo "timeout" | tee -a "$LOG"; exit 1; fi
  sleep 1
done
