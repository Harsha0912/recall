#!/bin/bash
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
export RECALL_NOTES_REPEAT=1
out="${1:-$(mktemp -d)}"
minutes="${2:-14}"
mkdir -p "$out"
swift build --build-tests --disable-index-store -debug-info-format none > "$out/build.log" 2>&1 || {
  tail -20 "$out/build.log"
  echo "BUILD FAILED"
  exit 1
}
load=()
for _ in $(seq $(( $(sysctl -n hw.ncpu) * 2 ))); do
  nice -n 5 yes > /dev/null &
  load+=($!)
done
trap 'kill "${load[@]}" 2> /dev/null' EXIT
end=$(( $(date +%s) + minutes * 60 ))
runs=0
bad=0
while (( $(date +%s) < end )); do
  runs=$(( runs + 1 ))
  only='MeetingNotesCloseTests/editingKeysWorkWithoutAnEditMenu'
  (( runs % 5 == 0 )) && only='MeetingNotesCloseTests'
  log="$out/run-$runs.log"
  swift test --skip-build --no-parallel --filter "$only" > "$log" 2>&1
  code=$?
  if (( code != 0 )) || ! grep -Eq 'Test run with [1-9][0-9]* tests? .*passed' "$log"; then
    bad=$(( bad + 1 ))
    echo "BAD run $runs exit $code"
    tail -45 "$log" | cut -c1-200
  else
    rm "$log"
  fi
done
echo "RUNS $runs BAD $bad"
echo "REPEAT DONE"
