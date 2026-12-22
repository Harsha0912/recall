#!/bin/bash
p=/private/tmp/recallclean; b="$1"; job="$2"; d="$p/quiet"; mkdir -p "$d"
echo "== $(date +%H:%M) $job" >> "$p/night.log"
cd "$p/src"
build() { swift build -c release -Xswiftc -enable-testing --disable-keychain --cache-path "$p/cache" --product "$1" > "$p/$1.log" 2>&1 || { grep -E 'error:' "$p/$1.log" | cut -c1-300 | sort -u | head -20 >> "$p/night.log"; echo "FAILED build $1" >> "$p/night.log"; }; }
if [ "$job" = app ]; then
  build RecallApp; build recall
  o=.build/release; a="$d/Quiet.app/Contents"; mkdir -p "$a/MacOS" "$d/data" "$d/models"
  cp "$o/RecallApp" "$a/MacOS/"; for f in "$o"/*.bundle; do [ -e "$f" ] && cp -R "$f" "$a/MacOS/"; done
  for n in Sparkle SQLCipher; do f=$(find .build -type d -name "$n.framework" -path '*macos*' | head -1); [ -n "$f" ] && cp -R "$f" "$a/MacOS/" || echo "NO $n" >> "$p/night.log"; mkdir -p "$o"; [ -d "$o/$n.framework" ] || cp -R "$f" "$o/"; done
  printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>invalid.recall.quiet-trial</string><key>CFBundleExecutable</key><string>RecallApp</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/></dict></plist>' > "$a/Info.plist"
  export RECALL_DATA_DIR="$d/data" RECALL_KEYCHAIN_SERVICE=invalid.recall.quiet-trial RECALL_MODELS_DIR="$d/models"
  echo '{"skipped":["accessibility","screenRecording","microphone"]}' > "$d/data/onboarding.json"
  "$a/MacOS/RecallApp" > "$d/app.out" 2>&1 & app=$!
  sleep 8; kill -0 $app 2>/dev/null || { echo "APP DID NOT START" >> "$p/night.log"; }
  for i in $(seq 44); do
    sleep 10
    kill -0 $app 2>/dev/null || { echo "APP ENDED" >> "$p/night.log"; break; }
    /usr/bin/python3 -I Tests/CleanupHunt/status.py "$d/data/app-status.json" $((i * 10 + 8)) >> "$d/status.out" 2>&1
    case $i in 14) /usr/sbin/screencapture -x "$d/shot.png"; sips -c 60 99999 --cropOffset 0 0 "$d/shot.png" > /dev/null 2>&1; sips -s format jpeg -s formatOptions 40 -Z 1100 "$d/shot.png" --out "$d/shot.jpg" > /dev/null 2>&1;; esac
  done
  kill $app 2>/dev/null
  { grep TRIAL "$d/app.out"; echo "STATUS FILE"; uniq -f 3 "$d/status.out"; } | cut -c1-400 | head -120 >> "$p/night.log"
  [ -s "$d/shot.jpg" ] && [ "$(stat -f %z "$d/shot.jpg")" -lt 14000 ] && echo "SHOT $(base64 < "$d/shot.jpg" | tr -d '\n')" >> "$p/night.log"
  security delete-generic-password -s invalid.recall.quiet-trial > /dev/null 2>&1
fi
if [ "$job" = ai ]; then
  h=cced9f8d2; git fetch -q https://github.com/Harsha0912/recall.git hunt/ai-app-cost-tools
  mkdir "$p/h" && git archive FETCH_HEAD Tests/PerfHunt | tar -x -C "$p/h"
  /usr/bin/python3 -I Tests/CleanupHunt/loss.py "$p/h/Tests/PerfHunt/PerfLoss.swift" 2>> "$p/night.log"
  /usr/bin/python3 -I "$p/h/Tests/PerfHunt/overlay.py" "$p/src" 2>> "$p/night.log"
  build PerfHunt; export PERF_DIMENSIONS=256 PERF_ERRORS=1
  .build/release/PerfHunt gen "$d/recallperf-year" 365 1200 2>&1 | tail -1 >> "$p/night.log"
  .build/release/PerfHunt loss "$d/recallperf-year" 2>&1 | cut -c1-400 >> "$p/night.log"
fi
case "$job" in
  app|ai) set --;;
  stalls) set -- "locked 180" "threads 330" "cost 300" "costoff 300";;
  calm) set -- "changing 1200" "still 1200" "excluded 1200" "paused 1200" "untrusted 1200";;
  busy) set -- "busy 600";;
esac
for x in "$@"; do ( set -- $x; "$b" "$1" "$d" "$2" > "$d/$1.log" 2>&1; echo "exit $?" >> "$d/$1.log" ) & done
wait
cat "$d"/*.log | cut -c1-300 >> "$p/night.log"
rm -rf "$d"; touch "$p/done"
