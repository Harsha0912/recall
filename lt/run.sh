#!/bin/bash
set -u -o pipefail
[ "$(uname -sm)" = 'Darwin arm64' ] || { echo NOT_A_MAC; exit 0; }
here=$(cd "$(dirname "$0")/.." && pwd)
p=$(mktemp -d /private/tmp/recalljob.XXXXXXXX) || exit 0
[ -n "$p" ] || exit 0
rc=0; t=Tests/RecallScreenTests/OCRTextReaderTests.swift; base=c2b47389a
echo "START $(date +%s) CPUS $(sysctl -n hw.ncpu) MODE proof"
git clone -q "$here" "$p/src" && cd "$p/src" || exit 0
echo "HEAD $(git rev-parse HEAD)"; eval "$(bash scripts/ci.sh groups)"
cp $t "$p/fixed.swift"; git show $base:$t > "$p/main.swift" 2>/dev/null || { git fetch -q https://github.com/Harsha0912/recall.git main && git show $base:$t > "$p/main.swift"; }
[ -s "$p/main.swift" ] || { echo NO_MAIN_FILE; exit 0; }
one() {
  LIBDISPATCH_COOPERATIVE_POOL_STRICT=$3 swift test --disable-keychain --cache-path "$p/cache" --skip-build --filter "$2" --skip "$probes|$legacy" > "$p/run.log" 2>&1 < /dev/null &
  pid=$!; w=0; while kill -0 $pid 2>/dev/null && [ $w -lt $4 ]; do sleep 2; w=$((w + 2)); done
  if kill -0 $pid 2>/dev/null; then echo "$1 STUCK after $w s, strict $3, $2"; pkill -9 -f "$p/src/.build"; kill -9 $pid 2>/dev/null; sleep 2
  else wait $pid; echo "$1 EXIT $? in $w s, strict $3, $2 $(grep -E 'Test run with' "$p/run.log" | tail -1)"; fi
  python3 - "$p/run.log" <<'Q'
import re,sys
t=open(sys.argv[1],errors="replace").read()
a=re.findall(r"◇ Test (?!run|case)(.+?) started\.",t); b=set(re.findall(r"[✔✘➜] Test (?!run|case)(.+?) (?:with \d+ test cases? )?(?:passed|failed|skipped)",t))
left=[x for x in dict.fromkeys(a) if x not in b]
if left: print("  not finished:",len(left),"; ".join(left[:6]))
for l in t.splitlines():
    if "✘" in l: print("  "+l[:260])
Q
}
for v in main fixed; do
  cp "$p/$v.swift" $t
  swift build --disable-keychain --cache-path "$p/cache" --build-tests > "$p/build.log" 2>&1 < /dev/null; c=$?; echo "BUILD $v EXIT $c"
  [ $c -eq 0 ] || { grep -E 'error: ' "$p/build.log" | grep -v SwiftCompile | cut -c1-300 | sort -u | head; rc=1; break; }
  one $v 'OCRTextReaderTests' 1 60
  [ $v = fixed ] && { one $v 'OCRTextReaderTests' 1 60; one $v '^RecallScreenTests\.' 1 240; one $v '^RecallScreenTests\.' 1 240; one $v '^RecallScreenTests\.' 0 240; }
done
echo "END $(date +%s) CHECK_EXIT=$rc"; rm -rf "$p"; exit 0
