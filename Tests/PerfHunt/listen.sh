#!/bin/bash
set -u
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Cloud Macs only. This plays sound and restarts capture."; exit 3; }
until=$(( $(date +%s) + ${1:-2280} )); kind=${2:-listen-churn}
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
tone=880; { [ "$kind" = listen-zeros ] || [ "$kind" = listen-cost ]; } && tone=0
marker kept $tone; one=$made; marker leftout 440; two=$made; sleep 5
echo "TONES kept pid $one leftout pid $two"
round=0; silent=0
if [ "$kind" = listen-cost ]; then
  for turn in on off on off; do
    [ $(( $(date +%s) + 260 )) -lt $until ] || break
    LISTEN_NO_SECOND=$([ $turn = off ] && echo 1 || echo 0) "$b" listen recall 240 < /dev/null > "$p/recall.log" 2>&1
    echo "COST $turn tries $(grep -c 'SECOND [0-9]* opens' "$p/recall.log") $(grep 'total CPU' "$p/recall.log" | cut -c6-60)"
  done
  kill $one $two; finish 0
fi
if [ "$kind" = listen-calm ] || [ "$kind" = listen-zeros ]; then
  left=$(( until - $(date +%s) - 60 )); [ $left -gt 1500 ] && left=1500
  "$b" listen recall $left < /dev/null > "$p/recall.log" 2>&1
  echo "CALM $kind seconds $left tries $(grep -c 'SECOND [0-9]* opens' "$p/recall.log") switches $(grep -c 'switch done' "$p/recall.log")"
  grep '^PERF listen' "$p/recall.log" | grep -E 'SECOND|status|total|recall-gets|recall-saves' | cut -c13-330 | tail -90
  kill $one $two; finish 0
fi
while [ $(( $(date +%s) + 330 )) -lt $until ]; do
  round=$((round + 1)); began=$(date '+%Y-%m-%d %H:%M:%S')
  "$b" return 45 keeps < /dev/null 2>&1 | grep '^PERF return sound' | cut -c6-120
  "$b" listen recall 260 < /dev/null > "$p/recall.log" 2>&1 & y=$!
  sleep 60; from=$(date '+%H:%M:%S')
  if [ "$kind" = listen-quiet ]; then sleep 1 & o=$!; : > "$p/other.log"; else "$b" answers picture-filters 8000 0 < /dev/null > "$p/other.log" 2>&1 & o=$!; fi
  for _ in $(seq 1 235); do kill -0 $y 2>/dev/null || break; sleep 1; done
  kill -9 $y $o 2>/dev/null; wait $y 2>/dev/null; wait $o 2>/dev/null
  echo "ROUND $round $kind other program from $from"
  grep '^PERF listen' "$p/recall.log" | grep -vE 'detail|nothing yet.* then tone|survey' | cut -c13-250 | head -90
  grep '^PERF answers' "$p/other.log" | grep -E 'no answer|new stream|error' | cut -c6-130
  /usr/bin/log show --start "$began" --style compact --predicate 'process == "coreaudiod" AND eventMessage CONTAINS "Audio IO Overload"' < /dev/null 2>/dev/null | grep -oE '[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]' | sort | uniq -c | awk '{n++; t+=$1; if(n<=110) l=l" "$2"x"$1} END{print "OVERLOADS tenths "n+0" messages "t+0":"l}'
  if grep -q 'recall-gets.* then ZERO' "$p/recall.log"; then
    silent=$((silent + 1))
    grep '^PERF listen' "$p/recall.log" | grep -E 'detail|survey' | cut -c13-330 | head -14
    if [ $silent -le 2 ]; then
      at=$(grep -E 'recall-gets.* then ZERO' "$p/recall.log" | awk '{print $3}' | cut -c1-8 | head -1); day=$(date '+%Y-%m-%d')
      s=$(date -j -v-3S -f '%Y-%m-%d %H:%M:%S' "$day $at" '+%Y-%m-%d %H:%M:%S'); e=$(date -j -v+2S -f '%Y-%m-%d %H:%M:%S' "$day $at" '+%Y-%m-%d %H:%M:%S')
      echo "SYSTEM LOG AROUND $at"
      /usr/bin/log show --start "$s" --end "$e" --style compact --predicate '(process == "replayd" OR process == "coreaudiod") AND (eventMessage CONTAINS[c] "audio" OR eventMessage CONTAINS[c] "tap" OR eventMessage CONTAINS[c] "exclu" OR eventMessage CONTAINS[c] "mute")' < /dev/null 2>/dev/null | cut -c12-230 | awk '{k=$0; sub(/^[^\]]*\]/,"",k); gsub(/0x[0-9a-f]+|[0-9]+/,"#",k); if(c[k]++<2)print}' | head -50
    fi
  fi
done
for m in kept leftout; do grep '^PERF marker' "$p/$m.log" | cut -c6- | awk -v m=$m '/tone seconds/{n++; if($NF<9.5)short++; next}{print}END{print m, "looks", n, "short", short+0}'; done
kill $one $two
echo "ROUNDS $round SILENT $silent"
finish 0
