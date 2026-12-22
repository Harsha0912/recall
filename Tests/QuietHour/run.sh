#!/bin/bash
p=/private/tmp/recallclean; d="$p/quiet"; mkdir -p "$d"; cd "$p/src"
echo "== $(date +%H:%M) hour" >> "$p/night.log"
o=.build/release; a="$d/Quiet.app/Contents"; mkdir -p "$a/MacOS" "$d/data" "$d/models"
cp "$o/RecallApp" "$a/MacOS/"; for f in "$o"/*.bundle; do [ -e "$f" ] && cp -R "$f" "$a/MacOS/"; done
for n in Sparkle SQLCipher; do f=$(find .build -type d -name "$n.framework" -path '*macos*' | head -1); [ -n "$f" ] && cp -R "$f" "$a/MacOS/" || echo "NO $n" >> "$p/night.log"; done
plist() { printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>%s</string><key>CFBundleExecutable</key><string>%s</string><key>CFBundlePackageType</key><string>APPL</string>%s</dict></plist>' "$1" "$2" "$3"; }
plist invalid.recall.quiet-trial RecallApp '<key>LSUIElement</key><true/>' > "$a/Info.plist"
swiftc -swift-version 5 -O Tests/QuietHour/Stage.swift -o "$d/Stage" 2> "$d/stage.err" || { grep error: "$d/stage.err" | head -5 >> "$p/night.log"; echo "FAILED stage" >> "$p/night.log"; }
for n in work secret; do b="$d/$n.app/Contents"; mkdir -p "$b/MacOS"; cp "$d/Stage" "$b/MacOS/Stage"; plist "invalid.stage.$n" Stage "<key>StageFile</key><string>$d/$n.mode</string>" > "$b/Info.plist"; echo still > "$d/$n.mode"; done
export RECALL_DATA_DIR="$d/data" RECALL_KEYCHAIN_SERVICE=invalid.recall.quiet-trial RECALL_MODELS_DIR="$d/models" RECALL_TEST_HOOKS=1 QUIET_COMMANDS="$d/commands"
echo '{"skipped":["accessibility","screenRecording","microphone"]}' > "$d/data/onboarding.json"
echo '{"excludedBundleIDs":["invalid.stage.secret"]}' > "$d/data/config.json"
caffeinate -d -t 4500 & 
"$a/MacOS/RecallApp" > "$d/app.out" 2>&1 & app=$!
sleep 10; kill -0 $app 2>/dev/null || { echo "APP DID NOT START" >> "$p/night.log"; tail -5 "$d/app.out" >> "$p/night.log"; }
tell() { echo "$1" > "$d/commands.new"; mv "$d/commands.new" "$d/commands"; }
scene() { echo "SCENE $1" >> "$d/app.out"; }
front() { echo "$2" > "$d/$1.mode"; open "$d/$1.app"; }
status() { echo "STATUS $(/usr/bin/python3 -I -c 'import json,sys
s=json.load(open(sys.argv[1])); print(s["state"],"|",s.get("message"))' "$d/data/app-status.json" 2>&1 | tail -1) FRONT $(lsappinfo info -only bundleid "$(lsappinfo front)" 2>/dev/null)" >> "$d/app.out"; }
hold() { sleep "$1"; status; }
scene "ordinary work with quiet stretches, 10 min"; front work work; hold 300; hold 300
scene "still screen, 10 min"; echo still > "$d/work.mode"; hold 300; hold 300
scene "video playing, 3 min"; front work video; hold 180
scene "video paused, 7 min"; echo still > "$d/work.mode"; hold 420
scene "only an excluded app in front, 6 min"; front secret busy; hold 360
scene "back to work, 2 min"; front work busy; echo still > "$d/secret.mode"; hold 120
scene "Recall paused, 8 min"; tell pause; hold 60; hold 420
scene "back from pause, 4 min"; tell resume; hold 240
scene "five short pauses"; for i in 1 2 3 4 5; do tell pause; sleep 15; tell resume; sleep 75; done; status
scene "made-up lock, 3 min"; tell lock; hold 180
scene "after the made-up unlock, 2 min"; tell unlock; hold 120
scene "text changing out of sight, 10 min"; front work hidden; hold 300; hold 300
scene "work, 2 min"; echo busy > "$d/work.mode"; hold 120
scene "STUCK DATABASE, a notice is right here"; tell hold; hold 85; hold 105
scene "work after the stuck database, 2 min"; hold 120
scene "display asleep, 4 min"; pkill caffeinate; pmset displaysleepnow >> "$d/app.out" 2>&1; sleep 20; echo "DISPLAY $(pmset -g powerstate IODisplayWrangler 2>/dev/null | tail -1) ASSERT $(pmset -g assertions | grep -c 'PreventUserIdleDisplaySleep  *1')" >> "$d/app.out"; hold 220
scene "display back, 3 min"; caffeinate -u -t 180 & front work busy; hold 180
kill -0 $app 2>/dev/null && echo "APP STILL RUNNING" >> "$d/app.out" || echo "APP ENDED EARLY" >> "$d/app.out"
kill $app; pkill -f "$d/Stage"; pkill -x Stage
grep -E '^(TRIAL|SCENE|STATUS|DISPLAY|APP|pmset)|rror' "$d/app.out" | cut -c1-230 | head -260 >> "$p/night.log"
security delete-generic-password -s invalid.recall.quiet-trial > /dev/null 2>&1
rm -rf "$d"; touch "$p/done"
