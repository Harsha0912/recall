#!/bin/bash
set -u
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
here=$(cd "$(dirname "$0")" && pwd)
work=/private/tmp/ownwindowtrial
alone() {
    /usr/bin/python3 - "$here/trial.sh" "$work/$1.txt" "$1" <<'PY'
import os, sys
script, out, step = sys.argv[1:]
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
os.execv("/bin/bash", ["/bin/bash", script, step])
PY
}
wait_for() {
    for _ in $(seq 32); do grep -q "^DONE $1" "$work/$1.txt" 2>/dev/null && { cat "$work/$1.txt"; return; }; sleep 2; done
    echo "NOT YET $1 $(date +%s)"
}
case "$1" in
start)
    mkdir "$work" || exit 2
    alone build
    echo "STARTED $(date +%s)" ;;
build)
    echo "MACOS $(sw_vers -productVersion)"
    xcrun swiftc -O -swift-version 5 "$here/probe.swift" -o "$work/probe" 2>&1 | grep error:
    [ -x "$work/probe" ] && echo "DONE build $(date +%s)" ;;
built) wait_for build ;;
plain)
    "$work/probe" ordinary 2>&1 | tee "$work/plain.txt"
    grep -q "question on screen true\|a question was there\|QUESTION" "$work/plain.txt" && { echo "TRIAL FINISHED with a question, detached not tried"; exit; }
    alone detached
    echo "DETACHED STARTED $(date +%s)" ;;
detached)
    sleep 8
    "$work/probe" detached
    echo "DONE detached $(date +%s)" ;;
look) wait_for detached; echo "TRIAL FINISHED $(date +%s)" ;;
esac
