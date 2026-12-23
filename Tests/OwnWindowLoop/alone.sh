#!/bin/bash
set -u
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
here=$(cd "$(dirname "$0")" && pwd)
out=/private/tmp/ownwindow-output.txt
case "$1" in
start)
    shift
    [ ! -e "$out" ] || { echo "Already started once."; exit 2; }
    /usr/bin/python3 - "$out" "$here/run.sh" "$@" <<'PY'
import os, sys
out, script, *words = sys.argv[1:]
if os.fork():
    os._exit(0)
os.setsid()
if os.fork():
    os._exit(0)
null = os.open("/dev/null", os.O_RDONLY)
file = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
os.dup2(null, 0)
os.dup2(file, 1)
os.dup2(file, 2)
os.closerange(3, 256)
os.execv("/bin/bash", ["/bin/bash", script, *words])
PY
    sleep 3
    echo "STARTED ALONE $(date +%s)"; head -3 "$out" ;;
look)
    for _ in $(seq 32); do
        grep -q "^OWN WINDOW LOOP FINISHED" "$out" && { cat "$out"; exit 0; }
        pgrep -f "$here/run.sh" > /dev/null || { sleep 3; grep -q "^OWN WINDOW LOOP FINISHED" "$out" && continue; cat "$out"; echo "LOOP GONE WITHOUT ITS LAST LINE $(date +%s)"; exit 0; }
        sleep 2
    done
    echo "NOT YET $(date +%s)"; tail -1 "$out" | cut -c1-200
    grep -E "^(BUILT|DARK|RESUMED|TRY|AGAIN|SEEDED|TABLE|PART|POINTER|COST|WANDER|OPENED|BREAK|COVERED|STOPPED)|^  SUM|^  [0-9]|RESUME" "$out" | cut -c1-240 ;;
esac
