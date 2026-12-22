#!/bin/bash
set -u
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Cloud Macs only. This plays sound and restarts capture."; exit 3; }
until=$(( $(date +%s) + ${1:-2280} ))
p=$(mktemp -d /private/tmp/recalljob.XXXXXXXX)
export PERF_CLOUD_MAC=1 PERF_DIR="$p/data" RECALL_MODELS_DIR="$p/models"
mkdir -p "$PERF_DIR" "$RECALL_MODELS_DIR"
echo "START $(date '+%H:%M:%S') MACOS $(sw_vers -productVersion) HEAD $(git rev-parse HEAD) TREE $(git rev-parse 'HEAD^{tree}')"
swift build --disable-keychain --build-path "$p/build" --cache-path "$p/cache" -c release -Xswiftc -enable-testing --product PerfHunt < /dev/null > "$p/build.log" 2>&1
code=$?
echo "BUILD EXIT $code"
finish() { cd /; rm -rf "$p"; echo "END $(date +%s) CHECK_EXIT=$1"; exit 0; }
[ $code -eq 0 ] || { grep 'error:' "$p/build.log" | cut -c1-300 | head -20; finish 23; }
b="$p/build/release/PerfHunt"
a="$p/Stage.app/Contents"; mkdir -p "$a/MacOS"; cp "$b" "$a/MacOS/Stage"
for x in "$p"/build/release/*.framework; do [ -e "$x" ] && cp -R "$x" "$a/MacOS/"; done
/usr/bin/plutil -create xml1 "$a/Info.plist"
for x in "CFBundleIdentifier test.example.stage" "CFBundleName Stage" "CFBundleExecutable Stage" "CFBundlePackageType APPL"; do /usr/bin/plutil -insert ${x% *} -string ${x#* } "$a/Info.plist"; done
marker() {
  mkdir -p "$p/$1.app"; cp -R "$a" "$p/$1.app/Contents"
  /usr/bin/plutil -replace CFBundleIdentifier -string "test.example.$1" "$p/$1.app/Contents/Info.plist"
  /usr/bin/codesign --force --deep -s - -i "test.example.$1" "$p/$1.app" > /dev/null 2>&1
  /usr/bin/open -n -g --env PERF_CLOUD_MAC=1 --stdout "$p/$1.log" --stderr "$p/$1.log" "$p/$1.app" --args marker "$2" "$1"
  sleep 4; made=$(pgrep -f "$p/$1.app/Contents/MacOS/Stage" | head -1)
}
marker kept 880; one=$made; marker leftout 440; two=$made; sleep 5
echo "TONES kept pid $one leftout pid $two"
round=0; onsets=0
while [ $(( $(date +%s) + 130 )) -lt $until ]; do
  round=$((round + 1)); kind=burst; [ $((round % 4)) -eq 0 ] && kind=control
  [ $round -eq 1 ] || { pkill -9 -x replayd; sleep 2; }
  "$b" listen plain 100 < /dev/null > "$p/plain.log" 2>&1 & x=$!
  "$b" listen recall 100 < /dev/null > "$p/recall.log" 2>&1 & y=$!
  sleep 30; from=$(date '+%H:%M:%S'); said=none
  if [ $kind = burst ]; then said=$("$b" answers picture-filters 3300 0 < /dev/null 2>&1 | grep '^PERF' | tail -1 | cut -c6-110); fi
  to=$(date '+%H:%M:%S')
  for _ in $(seq 1 100); do alive=0; for q in $x $y; do kill -0 $q 2>/dev/null && alive=1; done; [ $alive = 1 ] || break; sleep 1; done
  for q in $x $y; do kill -9 $q 2>/dev/null; wait $q 2>/dev/null; done
  echo "ROUND $round $kind $from to $to $said"
  for log in plain recall; do
    grep '^PERF listen total' "$p/$log.log" | cut -c13-190
    grep '^PERF listen' "$p/$log.log" | grep -E ' then |no samples|ended|did not|failed|error|no answer' | grep -vE 'nothing yet.* then tone' | cut -c13-190 | head -12
  done
  if grep -qE '(recall-gets|plain).* then ZERO' "$p/plain.log" "$p/recall.log"; then
    onsets=$((onsets + 1)); [ $onsets -le 4 ] && grep '^PERF listen' "$p/recall.log" | grep -E 'recall (starts|changes|filter|capture|survey)|status' | cut -c13-300 | tail -16
    if [ $onsets -le 2 ]; then
      at=$(cat "$p/recall.log" "$p/plain.log" | grep -E '(recall-gets|plain).* then ZERO' | awk '{print $3}' | cut -c1-8 | sort | head -1); day=$(date '+%Y-%m-%d')
      s=$(date -j -v-3S -f '%Y-%m-%d %H:%M:%S' "$day $at" '+%Y-%m-%d %H:%M:%S'); e=$(date -j -v+2S -f '%Y-%m-%d %H:%M:%S' "$day $at" '+%Y-%m-%d %H:%M:%S')
      echo "SYSTEM LOG AROUND $at"
      /usr/bin/log show --start "$s" --end "$e" --style compact --predicate '(process == "replayd" OR process == "coreaudiod") AND (eventMessage CONTAINS[c] "audio" OR eventMessage CONTAINS[c] "tap" OR eventMessage CONTAINS[c] "exclu" OR eventMessage CONTAINS[c] "mute")' < /dev/null 2>/dev/null | cut -c12-210 | awk '{k=$0; sub(/^[^\]]*\]/,"",k); gsub(/0x[0-9a-f]+|[0-9]+/,"#",k); if(c[k]++<2)print}' | head -40
    fi
  fi
done
for m in kept leftout; do grep '^PERF marker' "$p/$m.log" | cut -c6- | awk -v m=$m '/tone seconds/{n++; if($NF<9.5)short++; next}{print}END{print m, "looks", n, "short", short+0}'; done
kill $one $two
echo "ROUNDS $round WITH ZEROS $onsets"
finish 0
