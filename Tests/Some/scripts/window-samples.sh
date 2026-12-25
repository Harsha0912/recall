#!/bin/bash
set -uo pipefail
ran=0
failed=0
one() {
  local name=$1 pattern=$2 log run pid=""
  log="$(mktemp)"
  swift test --skip-build --no-parallel --filter "$pattern" > "$log" 2>&1 &
  run=$!
  for _ in $(seq 600); do
    pid="$(pgrep -f 'swiftpm-testing-helper.*--testing-library swift-testing' | head -n 1)"
    [[ -n "$pid" ]] && break
    kill -0 "$run" 2> /dev/null || break
    sleep 0.1
  done
  ran=$((ran + 1))
  echo "WINDOW SAMPLE $name, process ${pid:-not found}"
  if [[ -z "$pid" ]]; then
    failed=$((failed + 1))
  else
    sleep 5
    ps -o pid,pcpu,time,state -p "$pid"
    sudo -n sample "$pid" 8 1 -mayDie -file "$RUNNER_TEMP/$name-sample.txt" > /dev/null 2>&1
    ps -o pid,pcpu,time,state -p "$pid"
    if [[ -s "$RUNNER_TEMP/$name-sample.txt" ]]; then
      sudo -n cat "$RUNNER_TEMP/$name-sample.txt" | head -n 4000
    else
      echo "sample failed"
      failed=$((failed + 1))
    fi
  fi
  wait "$run" || failed=$((failed + 1))
  echo "WINDOW SAMPLE $name ended"
  grep -E 'Test .*(passed|failed) after' "$log"
}
one focus '^RecallAppTests\..*leavingRemoteMCPThroughAResultKeepsTheKeyboardInTheSearchField\('
one zoom '^RecallAppTests\..*timelineZoomButtonsTakeEdgeClicksAndLeaveRoomToCancel\('
echo "CHECKS: $ran ran, $failed failed"
exit "$((failed > 0))"
