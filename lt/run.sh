#!/bin/bash
set -u -o pipefail
[ "$(uname -sm)" = 'Darwin arm64' ] || { echo NOT_A_MAC; exit 0; }
mode=${1:-rough}
case "$mode" in
  rough) runs='savesInterruptedAtTheWorst:71000000:360 savesInterruptedAtTheWorst:72000000:360 savesInterruptedAtTheWorst:73000000:360';;
  calls) runs='callsStoppedAtTheWorst:71000000:300 callsStoppedAtTheWorst:72000000:300 callsStoppedAtTheWorst:73000000:300';;
  callcheck) runs='callsStoppedAtTheWorst:71000000:60';;
  recorders) runs='realRecordersKeep:10000000:300 realRecordersKeep:10100000:300 realRecordersKeep:10200000:300 oneLongSession:30000000:300';;
  handles) runs='oneLongSession:30000000:100';;
  appsab) exec bash "$(dirname "$0")/apps.sh";;
  timings) runs='statusMatchesThePort:40100000:300 d_manyClients:50000000:300';;
  *) echo BAD_MODE; exit 0;;
esac
here=$(cd "$(dirname "$0")/.." && pwd)
p=$(mktemp -d /private/tmp/recalljob.XXXXXXXX) || exit 0
[ -n "$p" ] || exit 0
rc=0
echo "START $(date +%s) CPUS $(sysctl -n hw.ncpu) MODE $mode"
git clone -q "$here" "$p/src" && cd "$p/src" || exit 0
git checkout -q --detach "$(git -C "$here" rev-parse HEAD)"
echo "HEAD $(git rev-parse HEAD)"
swift build --disable-keychain --cache-path "$p/cache" --build-tests > "$p/build.log" 2>&1 < /dev/null; code=$?
echo "BUILD EXIT $code"
[ $code -eq 0 ] || { grep -E '\.swift:[0-9]+:[0-9]+: error:|error: ' "$p/build.log" | grep -v 'SwiftCompile' | cut -c1-300 | sort -u | head -40; grep -E -B8 '`- error:' "$p/build.log" | cut -c1-200 | head -60; rc=1; }
if [ $rc -eq 0 ]; then
  for run in $runs; do
    name=${run%%:*}; rest=${run#*:}; seed=${rest%%:*}; seconds=${rest#*:}
    mkdir -p "$p/tmp$seed"
    TMPDIR="$p/tmp$seed/" RECALL_STRESS_SEED=$seed RECALL_STRESS_SECONDS=$seconds swift test --disable-keychain --cache-path "$p/cache" --skip-build --no-parallel --filter "$name" > "$p/run.log" 2>&1 < /dev/null &
    pid=$!; waited=0
    while kill -0 $pid 2>/dev/null && [ $waited -lt $((seconds * 2 + 300)) ]; do sleep 5; waited=$((waited + 5)); done
    if kill -0 $pid 2>/dev/null; then
      echo "HUNG $name seed $seed"
      inner=$(pgrep -f "$p/src/.build" | tail -1)
      /usr/bin/sample "$inner" 3 -file "$p/sample.txt" > /dev/null 2>&1
      grep -E 'Recall|semaphore|usleep|sqlite' "$p/sample.txt" | cut -c1-200 | head -70
      pkill -f "$p/src/.build"; kill -9 $pid 2>/dev/null; rc=1
    else
      wait $pid; code=$?
      echo "RUN $name seed $seed SECONDS $waited EXIT $code"
      [ $code -eq 0 ] || rc=2
    fi
    grep -E '^NIGHT' "$p/run.log" | cut -c1-500
    echo "LATE $(grep -c '^error: LATE' "$p/run.log") UNSURE $(grep -c '^error: UNSURE' "$p/run.log")"
    echo "KINDS"; grep -E '^error: (ROUGH|CALLS|TOGETHER|LONG|SERVER|LIKE|SOURCE)' "$p/run.log" | sed -E 's/seed [0-9]+//; s/cycles [0-9]+ //; s/(allowed|blocked)[0-9]+word/\1/; s/\[.*\]/[files]/; s/ [|] .*[|] saved [0-9]+/ /; s/storm [0-9]+ round [0-9]+//' | cut -c1-260 | sort | uniq -c | sort -rn | head -40
    echo "FIRST"; grep -E '^error: ' "$p/run.log" | grep -vE 'LATE|UNSURE' | cut -c1-600 | head -14
    grep -E '✘|Fatal|unexpected signal' "$p/run.log" | cut -c1-260 | head -8
  done
fi
echo "END $(date +%s) CHECK_EXIT=$rc"
exit 0
