#!/bin/bash
set -uo pipefail
filter="$1"
times="$2"
sample="${3:-}"
ran=0
failed=0
for turn in $(seq "$times"); do
  began="$(mktemp)"
  log="$(mktemp)"
  swift test --skip-build --no-parallel --filter "$filter" > "$log" 2>&1
  code=$?
  ran=$((ran + 1))
  line="$(grep -E 'Test run with [0-9]+ tests? .*(passed|failed)' "$log" | tail -n 1)"
  echo "Turn $turn: code $code, ${line:-no result line}"
  if [[ $code != 0 || "$line" != *passed* ]]; then
    failed=$((failed + 1))
    grep -E 'error:|✘|signal' "$log" | cut -c1-900 | head -n 10
    sleep 20
    find "$HOME/Library/Logs/DiagnosticReports" /Library/Logs/DiagnosticReports -type f -newer "$began" -name '*.ips' 2> /dev/null | head -n 2 |
      while IFS= read -r report; do
        echo "Report $(basename "$report")"
        sudo -n cat "$report" | /usr/bin/python3 -I -c '
import json, sys
text = sys.stdin.read()
report = json.loads(text.split("\n", 1)[1])
print(report.get("exception"), report.get("termination"), report.get("asi"))
images = report.get("usedImages", [])
faulting = report.get("faultingThread")
for number, thread in enumerate(report.get("threads", [])):
    if number != faulting and number > 25:
        continue
    print("Thread", number, thread.get("queue") or thread.get("name") or "", "CRASHED" if number == faulting else "")
    for frame in thread.get("frames", [])[: 40 if number == faulting else 14]:
        image = images[frame["imageIndex"]].get("name", "?") if frame.get("imageIndex", -1) < len(images) else "?"
        print("   ", image, frame.get("symbol", hex(frame.get("imageOffset", 0)))[:160], (frame.get("sourceFile") or "")[-60:], frame.get("sourceLine") or "")
'
      done
  fi
done
if [[ -n "$sample" ]]; then
  one() {
    local name=$1 pattern=$2 log run pid=""
    log="$(mktemp)"
    swift test --skip-build --no-parallel --filter "$pattern" > "$log" 2>&1 &
    run=$!
    for _ in $(seq 600); do
      grep -q 'Test .* started' "$log" && break
      kill -0 "$run" 2> /dev/null || break
      sleep 0.1
    done
    sleep 4
    pid="$(pgrep -f 'swiftpm-testing-helper' | head -n 1)"
    echo "WINDOW SAMPLE $name, process ${pid:-not found}"
    if [[ -n "$pid" ]]; then
      ps -o pid,pcpu,time,state -p "$pid"
      sudo -n sample "$pid" 8 1 -mayDie -file "$RUNNER_TEMP/$name-sample.txt" > /dev/null 2>&1 || echo "sample failed"
      ps -o pid,pcpu,time,state -p "$pid"
      sudo -n cat "$RUNNER_TEMP/$name-sample.txt" | head -n 2500
    fi
    wait "$run"
    echo "WINDOW SAMPLE $name ended $?"
    grep -E 'Test .*(passed|failed) after' "$log"
  }
  one focus '^RecallAppTests\..*leavingRemoteMCPThroughAResultKeepsTheKeyboardInTheSearchField\('
  one zoom '^RecallAppTests\..*timelineZoomButtonsTakeEdgeClicksAndLeaveRoomToCancel\('
fi
echo "CHECKS: $ran ran, $failed failed"
exit "$((failed > 0))"
