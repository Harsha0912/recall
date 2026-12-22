#!/bin/bash
set -u -o pipefail
[ "$(uname -sm)" = 'Darwin arm64' ] || { echo NOT_A_MAC; exit 0; }
here=$(cd "$(dirname "$0")/.." && pwd)
p=$(mktemp -d /private/tmp/recalljob.XXXXXXXX) || exit 0
[ -n "$p" ] || exit 0
rc=0
echo "START $(date +%s) CPUS $(sysctl -n hw.ncpu)"
git clone -q "$here" "$p/src" && cd "$p/src" || exit 0
git checkout -q --detach "$(git -C "$here" rev-parse HEAD)"
echo "HEAD $(git rev-parse HEAD)"
swift build --disable-keychain --cache-path "$p/cache" --build-tests > "$p/build.log" 2>&1 < /dev/null; code=$?
echo "BUILD EXIT $code"
[ $code -eq 0 ] || { grep -E -B12 'error:' "$p/build.log" | grep -v 'SwiftCompile' | cut -c1-300 | head -60; rc=1; }
if [ $rc -eq 0 ]; then
  swift test --disable-keychain --cache-path "$p/cache" --skip-build --filter 'RecallStorageTests.*(aCleanupBeforeTheLock|theLastFileIsLocked|aCleanupThatTakesEvery|anUnfinishedFileIsKept)' > "$p/own.log" 2>&1 < /dev/null; code=$?
  echo "OWN TESTS EXIT $code"; grep -E '✘|✔|Test run' "$p/own.log" | cut -c1-260 | head -20
  [ $code -eq 0 ] || rc=2
  for seed in 71000000 72000000 73000000; do
    mkdir -p "$p/tmp$seed"
    TMPDIR="$p/tmp$seed/" RECALL_STRESS_SEED=$seed RECALL_STRESS_SECONDS=360 swift test --disable-keychain --cache-path "$p/cache" --skip-build --no-parallel --filter savesInterruptedAtTheWorst > "$p/run.log" 2>&1 < /dev/null &
    pid=$!; waited=0
    while kill -0 $pid 2>/dev/null && [ $waited -lt 660 ]; do sleep 5; waited=$((waited + 5)); done
    if kill -0 $pid 2>/dev/null; then
      echo "HUNG seed $seed"
      inner=$(pgrep -f "$p/src/.build" | tail -1)
      /usr/bin/sample "$inner" 3 -file "$p/sample.txt" > /dev/null 2>&1
      grep -E 'Recall|semaphore|usleep|sqlite' "$p/sample.txt" | cut -c1-200 | head -70
      pkill -f "$p/src/.build"; kill -9 $pid 2>/dev/null; rc=1
    else
      wait $pid; code=$?
      echo "RUN seed $seed SECONDS $waited EXIT $code"
      [ $code -eq 0 ] || rc=2
    fi
    grep -E '^NIGHT' "$p/run.log" | cut -c1-400; echo "LATE $(grep -c '^error: LATE' "$p/run.log") UNSURE $(grep -c '^error: UNSURE' "$p/run.log")"; grep -E '^error: (LATE|UNSURE)' "$p/run.log" | cut -c1-220 | head -6
    echo "KINDS"; grep '^error: ROUGH' "$p/run.log" | sed -E 's/seed [0-9]+ cycles [0-9]+ //; s/(allowed|blocked)[0-9]+word/\1/; s/\[.*\]/[files]/; s/gave up on [0-9]+/gave up on N/; s/ [|] .*[|] saved [0-9]+/ /' | sort | uniq -c | sort -rn | head -25
    grep -E '^error: ROUGH' "$p/run.log" | cut -c1-700 | head -12
    grep -E '✘|Fatal|unexpected signal' "$p/run.log" | cut -c1-260 | head -8
  done
fi
echo "END $(date +%s) CHECK_EXIT=$rc"
exit 0
