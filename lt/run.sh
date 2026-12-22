#!/bin/bash
set -u -o pipefail
[ "$(uname -sm)" = 'Darwin arm64' ] || { echo NOT_A_MAC; exit 0; }
mode=${1:-turns}
here=$(cd "$(dirname "$0")/.." && pwd)
p=$(mktemp -d /private/tmp/recalljob.XXXXXXXX) || exit 0
[ -n "$p" ] || exit 0
rc=0
echo "START $(date +%s) CPUS $(sysctl -n hw.ncpu) MODE $mode"
echo "HEAD $(git -C "$here" rev-parse HEAD)"
o="--disable-keychain --cache-path $p/cache"
parent=parent:61ba1161be68105f98ba97d155623aa704389000; old=old:f0ea44195d4fcb6807fa249843f3d3a80a249032; new=new:cbee3b42621608af0aaaf9cd6714d0d04f8ceb70
newest=new:81a93cdfbaf1f898e8f467f5ec601ed0f82a03b8; newestparent=parent:84a842769b2cd60e4995fd0acbb53527a8781e27
seconds=120; order="parent old new"
case "$mode" in
  turnsnewest*) versions="$newestparent $newest"; order="parent new"; mode=turns;;
  serverboth*) versions="$newestparent $newest";;
  servernewest*) versions="$newest";;
  servermain*) versions="$newestparent";;
  turns) versions="$parent $old $new";; serverparent) versions="$parent";; *) versions="$new";;
esac
for v in $versions; do
  n=${v%%:*}
  git clone -q "$here" "$p/$n"
  git -C "$p/$n" cat-file -e "${v#*:}^{commit}" 2>/dev/null || git -C "$p/$n" fetch -q https://github.com/Harsha0912/recall.git "${v#*:}"
  git -C "$p/$n" checkout -q --detach "${v#*:}" || { echo "NO_CHECKOUT $v"; exit 0; }
  if [ "$mode" = turns ]; then
    cp "$here/lt/ZZContext.swift" "$p/$n/Tests/RecallServerTests/"
    [ $n = new ] && sed -i '' 's/TestServer.start()/TestServer.start(lanes: .shared)/' "$p/$n/Tests/RecallServerTests/ZZContext.swift"
  fi
  /usr/bin/python3 -I - "$p/$n/Tests/RecallServerTests/UpdateRestartContinuityTests.swift" <<'PYTHON'
import sys
p = sys.argv[1]; s = open(p).read()
a = "    let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)\n"
assert s.count(a) == 1
s = s.replace(a, """    let began = Date()
    let answer: (Data, URLResponse)
    do { answer = try await URLSession(configuration: .ephemeral).data(for: request) } catch {
        print("STEP \\(method) \\(path) token \\(token?.count ?? 0) FAILED \\((error as? URLError)?.code.rawValue ?? 0) after \\(Date().timeIntervalSince(began))")
        throw error
    }
    let (data, response) = answer
    print("STEP \\(method) \\(path) token \\(token?.count ?? 0) took \\(Date().timeIntervalSince(began))")
""")
open(p, "w").write(s)
PYTHON
  echo "VERSION $n $(git -C "$p/$n" rev-parse HEAD)"
  (cd "$p/$n" && swift build $o --build-tests) > "$p/$n.log" 2>&1 < /dev/null; code=$?
  echo "BUILD $n EXIT $code"
  [ $code -eq 0 ] || { grep -E 'error: ' "$p/$n.log" | grep -v SwiftCompile | cut -c1-300 | sort -u | head; rc=1; }
done
if [ $rc -eq 0 ] && [ "$mode" = turns ]; then
  for gap in 20 2000; do for n in $order; do
    echo "=== $n, a save every $gap ms"
    (cd "$p/$n" && RECALL_STRESS_SECONDS=120 RECALL_WRITE_GAP_MS=$gap swift test $o --skip-build --no-parallel --filter contextAnswersWhileManyAppsAsk) > "$p/run.log" 2>&1 < /dev/null || rc=2
    grep -E '^CONTEXT|✘|Fatal' "$p/run.log" | cut -c1-600
  done; done
elif [ $rc -eq 0 ] && [ "${mode#serverboth}" != "$mode" ]; then
  good_parent=0; bad_parent=0; good_new=0; bad_new=0; end=$(($(date +%s) + 2340)); i=0
  while [ $i -lt 60 ] && [ "$(date +%s)" -lt $end ]; do
    i=$((i + 1)); pair="parent new"; [ $((i % 2)) -eq 0 ] && pair="new parent"
    for n in $pair; do
      if (cd "$p/$n" && swift test $o --skip-build --filter '^RecallServerTests\.') > "$p/run.log" 2>&1 < /dev/null; then eval "good_$n=\$((good_$n + 1))"
      else eval "bad_$n=\$((bad_$n + 1))"; echo "FAILED $n round $i"; grep -E '✘ Test [a-zA-Z]+\(|recorded an issue' "$p/run.log" | cut -c1-260 | head -4; grep -E '^STEP' "$p/run.log"; fi
      grep -E '^STEP' "$p/run.log" | head -1 | sed "s/^STEP/FIRST $n/" >> "$p/first.txt"
    done
    [ $((i % 10)) -eq 0 ] && echo "SO_FAR $i parent $good_parent/$bad_parent new $good_new/$bad_new"
  done
  echo "SERVER BOTH parent passed $good_parent failed $bad_parent, new passed $good_new failed $bad_new"
  for n in parent new; do echo "FIRST_REQUEST_SECONDS $n $(grep "^FIRST $n" "$p/first.txt" | grep -oE '(took|after) [0-9.e-]+' | awk '{print $2}' | sort -g | awk '{a[NR]=$1} END {print "n",NR,"middle",a[int((NR+1)/2)],"p90",a[int(NR*0.9)],"max",a[NR]}')"; done
elif [ $rc -eq 0 ]; then
  bad=0; good=0; end=$(($(date +%s) + 1200))
  while [ $((good + bad)) -lt 60 ] && [ "$(date +%s)" -lt $end ]; do
    if (cd "$p/$n" && swift test $o --skip-build --filter '^RecallServerTests\.') > "$p/run.log" 2>&1 < /dev/null; then good=$((good + 1)); else bad=$((bad + 1)); grep -E '✘ Test [a-zA-Z]+\(|recorded an issue' "$p/run.log" | cut -c1-260 | head -4; grep -E '^STEP' "$p/run.log"; fi
  done
  echo "SERVER GROUP passed $good failed $bad $(grep -E 'Test run with' "$p/run.log" | tail -1)"
fi
echo "END $(date +%s) CHECK_EXIT=$rc"
exit 0
