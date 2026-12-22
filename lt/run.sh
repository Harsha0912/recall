#!/bin/bash
set -u -o pipefail
[ "$(uname -sm)" = 'Darwin arm64' ] || { echo NOT_A_MAC; exit 0; }
times=${1#screen}; times=${times:-4}
here=$(cd "$(dirname "$0")/.." && pwd)
p=$(mktemp -d /private/tmp/recalljob.XXXXXXXX) || exit 0
[ -n "$p" ] || exit 0
rc=0
echo "START $(date +%s) CPUS $(sysctl -n hw.ncpu) MODE screen"
git clone -q "$here" "$p/src" && cd "$p/src" || exit 0
git checkout -q --detach "$(git -C "$here" rev-parse HEAD)"
echo "HEAD $(git rev-parse HEAD)"
eval "$(bash scripts/ci.sh groups)"
swift build --disable-keychain --cache-path "$p/cache" --build-tests > "$p/build.log" 2>&1 < /dev/null; code=$?
echo "BUILD EXIT $code"
[ $code -eq 0 ] || { grep -E 'error: ' "$p/build.log" | grep -v SwiftCompile | cut -c1-300 | sort -u | head -20; rc=1; times=0; }
for i in $(seq 1 $times); do
  swift test --disable-keychain --cache-path "$p/cache" --skip-build --filter '^RecallScreenTests\.' --skip "$probes|$legacy" > "$p/run.log" 2>&1 < /dev/null &
  pid=$!; waited=0
  while kill -0 $pid 2>/dev/null && [ $waited -lt 420 ]; do sleep 5; waited=$((waited + 5)); done
  if kill -0 $pid 2>/dev/null; then
    echo "HUNG run $i after $waited s"
    rc=2
    inner=$(ps -axo pid=,rss=,command= | grep "$p/src/.build" | grep -v grep | sort -k2 -n | tail -1 | awk '{print $1}')
    echo "CPU $(ps -o %cpu=,time=,rss= -p "$inner")"
    /usr/bin/sample "$inner" 3 -file "$p/sample.txt" > /dev/null 2>&1
    echo "THREADS $(grep -cE '^    [0-9]+ Thread_' "$p/sample.txt")"
    echo "STACKS"; grep -E 'RecallScreenTests|RecallPackageTests|semaphore|__ulock|usleep|psynch|sqlite3_|flock|mach_msg' "$p/sample.txt" | sed -E 's/^[ +!:|]*//; s/\[0x[0-9a-f]+\]//' | cut -c1-190 | sort | uniq -c | sort -rn | head -60
    python3 - "$p/run.log" <<'Q'
import re,sys
t=open(sys.argv[1],errors="replace").read()
started=re.findall(r"◇ Test (?!run|case)(.+?) started\.",t); done=re.findall(r"[✔✘➜] Test (?!run|case)(.+?) (?:with \d+ test cases? )?(?:passed|failed|skipped)",t)
left=[s for s in dict.fromkeys(started) if s not in set(done)]
print("STARTED",len(started),"DONE",len(done),"LEFT",len(left)); print("\n".join("  left "+s for s in left[:40]))
Q
    pkill -9 -f "$p/src"; kill -9 $pid 2>/dev/null; sleep 2
  else
    wait $pid; code=$?
    echo "RUN screen $i SECONDS $waited EXIT $code"; [ $code -eq 0 ] || rc=2
    grep -E 'Test run with' "$p/run.log"; grep -E '✘|Fatal|unexpected signal' "$p/run.log" | cut -c1-300 | head -10
  fi
done
echo "END $(date +%s) CHECK_EXIT=$rc"
exit 0
