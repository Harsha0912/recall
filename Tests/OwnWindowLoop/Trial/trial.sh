#!/bin/bash
set -u
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
here=$(cd "$(dirname "$0")" && pwd)
work=/private/tmp/ownwindowtrial
case "$1" in
start)
    mkdir "$work" || exit 2
    echo "MACOS $(sw_vers -productVersion) TMUX $(command -v tmux || echo none)"
    xcrun swiftc -O -swift-version 5 "$here/probe.swift" -o "$work/probe" 2>&1 | grep error:
    [ -x "$work/probe" ] || exit 4
    /usr/bin/python3 - "$here/trial.sh" "$work/detached.txt" <<'PY'
import os, sys
script, out = sys.argv[1:]
if os.fork():
    os._exit(0)
os.setsid()
if os.fork():
    os._exit(0)
null = os.open("/dev/null", os.O_RDONLY)
file = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
os.dup2(null, 0)
os.dup2(file, 1)
os.dup2(file, 2)
os.closerange(3, 256)
os.execv("/bin/bash", ["/bin/bash", script, "detached"])
PY
    echo "STARTED $(date +%s)" ;;
detached)
    sleep 8
    echo "DETACHED BEGINS $(date +%s) parent $PPID"
    "$work/probe" detached
    if command -v tmux > /dev/null; then
        tmux -L ownwindowtrial new-session -d "'$work/probe' tmux > '$work/tmux.txt' 2>&1"
        sleep 45
        cat "$work/tmux.txt"
        tmux -L ownwindowtrial kill-server 2>/dev/null
    fi
    echo "DETACHED DONE $(date +%s)" ;;
look)
    for _ in $(seq 60); do grep -q "^DETACHED DONE" "$work/detached.txt" && break; sleep 2; done
    cat "$work/detached.txt"
    echo "LOOKED $(date +%s)" ;;
plain)
    "$work/probe" ordinary
    echo "TRIAL FINISHED $(date +%s)" ;;
esac
