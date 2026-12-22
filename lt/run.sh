#!/bin/bash
set -u -o pipefail
[ "$(uname -sm)" = 'Darwin arm64' ] || { echo NOT_A_MAC; exit 0; }
here=$(cd "$(dirname "$0")/.." && pwd)
p=$(mktemp -d /private/tmp/recalljob.XXXXXXXX) || exit 0
[ -n "$p" ] || exit 0
rc=0
echo "START $(date +%s) CPUS $(sysctl -n hw.ncpu) MODE context"
echo "HEAD $(git -C "$here" rev-parse HEAD)"
o="--disable-keychain --cache-path $p/cache"
for v in before:062d1660 turns:f0ea44195d4fcb6807fa249843f3d3a80a249032; do
  n=${v%%:*}
  git clone -q "$here" "$p/$n" && git -C "$p/$n" checkout -q --detach "${v#*:}" || { echo "NO_CHECKOUT $v"; exit 0; }
  cp "$here/lt/ZZContext.swift" "$p/$n/Tests/RecallServerTests/"
  echo "VERSION $n $(git -C "$p/$n" rev-parse HEAD)"
  (cd "$p/$n" && swift build $o --build-tests) > "$p/$n.log" 2>&1 < /dev/null; code=$?
  echo "BUILD $n EXIT $code"
  [ $code -eq 0 ] || { grep -E 'error: ' "$p/$n.log" | grep -v SwiftCompile | cut -c1-300 | sort -u | head; rc=1; }
done
if [ $rc -eq 0 ]; then
  for gap in 20 2000; do for n in before turns; do
    echo "=== $n, a save every $gap ms"
    (cd "$p/$n" && RECALL_STRESS_SECONDS=120 RECALL_WRITE_GAP_MS=$gap swift test $o --skip-build --no-parallel --filter contextAnswersWhileManyAppsAsk) > "$p/run.log" 2>&1 < /dev/null || rc=2
    grep -E '^CONTEXT|✘|Fatal' "$p/run.log" | cut -c1-600
  done; done
  echo "=== the failing test, 40 times on turns"
  bad=0; for i in $(seq 1 40); do (cd "$p/turns" && swift test $o --skip-build --filter '^RecallServerTests\.') > "$p/run.log" 2>&1 < /dev/null || { bad=$((bad + 1)); grep -E '✘ Test [a-zA-Z]+\(' "$p/run.log" | cut -c1-240 | head -3; }; done
  echo "SERVER GROUP failed $bad of 40"
fi
echo "END $(date +%s) CHECK_EXIT=$rc"
exit 0
