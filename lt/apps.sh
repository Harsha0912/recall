#!/bin/bash
set -u -o pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
p=$(mktemp -d /private/tmp/recalljob.XXXXXXXX) || exit 0
[ -n "$p" ] || exit 0
rc=0; main=bef25e4bcea565265f9a4b3e5cab164bf11188aa
echo "START $(date +%s) CPUS $(sysctl -n hw.ncpu) MODE appsab"; echo "HEAD $(git -C "$here" rev-parse HEAD)"
o="--disable-keychain --cache-path $p/cache"
for n in main all; do
  git clone -q "$here" "$p/$n"
  if [ $n = main ]; then
    git -C "$p/$n" cat-file -e "$main^{commit}" 2>/dev/null || git -C "$p/$n" fetch -q https://github.com/Harsha0912/recall.git "$main"
    git -C "$p/$n" checkout -q --detach "$main" || { echo NO_CHECKOUT; exit 0; }
    cp "$here"/Tests/RecallServerTests/ZZServer*.swift "$p/$n/Tests/RecallServerTests/"
  fi
  echo "VERSION $n $(git -C "$p/$n" rev-parse HEAD)"
  (cd "$p/$n" && swift build $o --build-tests) > "$p/$n.log" 2>&1 < /dev/null; code=$?
  echo "BUILD $n EXIT $code"; [ $code -eq 0 ] || { grep -E 'error: ' "$p/$n.log" | grep -v SwiftCompile | cut -c1-300 | sort -u | head; rc=1; }
done
if [ $rc -eq 0 ]; then
  i=0; for n in main all all main main all all main; do
    i=$((i + 1))
    (cd "$p/$n" && RECALL_STRESS_SEED=5000000$i RECALL_STRESS_SECONDS=100 swift test $o --skip-build --no-parallel --filter d_manyClientsWhileRecording) > "$p/run.log" 2>&1 < /dev/null
    echo "ROUND $i $n $(grep -E '^NIGHT APPS' "$p/run.log" | cut -c1-260)"
    echo "SLOW $n $(grep -c ' answered' "$p/run.log") EMPTY $(grep -c 'EMPTY$' "$p/run.log") LOAD $(sysctl -n vm.loadavg)"
    grep -E '^SLOWAT' "$p/run.log" | awk '{k=$2" "$6; c[k]++; if ($5>m[k]) m[k]=$5} END {for (k in c) print "  at", k, c[k] "x longest", m[k]}' | sort -k2 -n | head -14
    grep -E 'Fatal|unexpected signal' "$p/run.log" | head -3
  done
fi
echo "END $(date +%s) CHECK_EXIT=$rc"
rm -rf "$p"
exit 0
