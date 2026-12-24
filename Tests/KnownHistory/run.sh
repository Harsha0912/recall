#!/bin/bash
{
p=/private/tmp/recallclean; d="$p/known"; mkdir -p "$d/data" "$d/models"; cd "$p/src"
echo "== $(date +%H:%M) known history" >> "$p/night.log"
o=.build/release; a="$d/Known.app/Contents"; mkdir -p "$a/MacOS"
cp "$o/RecallApp" "$a/MacOS/"; for f in "$o"/*.bundle; do [ -e "$f" ] && cp -R "$f" "$a/MacOS/"; done
for n in Sparkle SQLCipher; do f=$(find .build -type d -name "$n.framework" -path '*macos*' | head -1); [ -n "$f" ] && cp -R "$f" "$a/MacOS/" || echo "NO $n" >> "$p/night.log"; done
plist() { printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>%s</string><key>CFBundleExecutable</key><string>%s</string><key>CFBundlePackageType</key><string>APPL</string>%s</dict></plist>' "$1" "$2" "$3"; }
plist invalid.recall.known-history RecallApp '<key>LSUIElement</key><true/>' > "$a/Info.plist"
swiftc -swift-version 5 -O Tests/KnownHistory/Stage.swift -o "$d/Stage" 2> "$d/stage.err" || echo "FAILED stage" >> "$p/night.log"
b="$d/work.app/Contents"; mkdir -p "$b/MacOS"; cp "$d/Stage" "$b/MacOS/Stage"; plist invalid.stage.work Stage "<key>StageFile</key><string>$d/work.mode</string>" > "$b/Info.plist"; echo busy > "$d/work.mode"
two="$d/two"; mkdir -p "$two/data"
swiftc -swift-version 5 -O Tests/KnownHistory/Pages.swift -o "$d/Pages" 2> "$d/pages.err" || { echo "FAILED pages" >> "$p/night.log"; grep error "$d/pages.err" | head -3 >> "$p/night.log"; }
c="$d/pages.app/Contents"; mkdir -p "$c/MacOS"; cp "$d/Pages" "$c/MacOS/Pages"; plist invalid.stage.pages Pages "<key>StageFile</key><string>$two/page.json</string>" > "$c/Info.plist"
stage="$d/work.app"; most=900; home="$d/data"; fix=""; [ -f Sources/RecallStorage/FrontPages.swift ] && fix=":fix"
export RECALL_DATA_DIR="$d/data" RECALL_KEYCHAIN_SERVICE=invalid.recall.known-history RECALL_MODELS_DIR="$d/models" RECALL_TEST_HOOKS=1 KNOWN_HISTORY="$d"
echo '{"skipped":["accessibility","screenRecording","microphone"]}' > "$d/data/onboarding.json"
echo '{"paused":false,"callMode":false,"visualRecordEnabled":true}' > "$d/data/control.json"
config() { printf '{"visualRecord":{"retentionDays":%s},"audio":{"retentionDays":%s},"storage":{"textRetentionDays":%s,"budgetGB":%s,"deleteOldTextWhenFull":%s}}' "$1" "$2" "$3" "$4" "$5" > "$home/config.json"; }
turn() {
  echo "TURN $1" >> "$d/app.out"; open "$stage"
  KNOWN_STEPS="$2" "$a/MacOS/RecallApp" >> "$d/app.out" 2>&1 & app=$!
  rm -f "$d/status.json"
  for i in $(seq $most); do kill -0 $app 2>/dev/null || break; grep -q '"retention"' "$home/app-status.json" 2>/dev/null && cp "$home/app-status.json" "$d/status.json"; sleep 1; done
  kill -0 $app 2>/dev/null && { echo "TURN TIMED OUT" >> "$d/app.out"; kill $app; sleep 5; kill -9 $app 2>/dev/null; }
  sed -n "$((shown + 1)),\$p" "$d/app.out" | grep -E '^(KNOWN|TURN)|rror' | cut -c1-900 | head -80 >> "$p/night.log"
  shown=$(wc -l < "$d/app.out"); sleep 3
  { echo "CLEANUP SAID $(grep '"retention"' "$d/status.json" 2>/dev/null | cut -c1-900)"; echo "DATES $(tr -d '\n' < "$home/cleanup-dates.json" 2>/dev/null) NOW $(date -u +%FT%TZ)"; echo "FILES $(ls "$home" | tr '\n' ' ')"; } >> "$p/night.log"
}
shown=0; : > "$d/app.out"
caffeinate -d -i -t 7200 &
config 300 300 300 1000 false
case "${1:-short}" in
short)
turn "make, delete while recording" "seed,wait:150,live:wanted,files,delete:15,files"
turn "after a restart, then with a timeline open" "same,open,delete:60,files"
turn "after another restart" "same,files";;
long)
turn "make, delete an hour" "seed,wait:150,live:wanted,delete:60,files"
turn "after a restart, then a day with a timeline open" "same,open,delete:1440,files"
turn "after another restart" "same,files";;
limits)
turn "make" "seed,files"
config 10 20 40 1000 false
turn "time limits" "limits:10:20:40,files"
turn "after a restart" "same,files";;
storage)
turn "make" "seed,fill,files"
config 300 300 300 1 false
turn "storage limit" "budget,files"
turn "after a restart" "same,files";;
full)
echo '{"paused":true,"callMode":false,"visualRecordEnabled":true}' > "$home/control.json"
turn "make, fill with text" "seed,text,files"
config 300 300 300 1 true
turn "full, with old text allowed to go" "textbudget,files";;
today)
echo '{"paused":true,"callMode":false,"visualRecordEnabled":true}' > "$home/control.json"
turn "make, fill with text" "seed,text,files"
rm -f "$home/cleanup-dates.json"
config 300 300 300 1 true
turn "full, with old text allowed to go, history from today" "textbudget,files"
config 300 300 300 1000 false
turn "full, after a restart" "same,textsame,files";;
last)
echo "WITH FIX ${fix:-no}" >> "$p/night.log"
echo '{"paused":true,"callMode":false,"visualRecordEnabled":true}' > "$home/control.json"
turn "make, fill with text" "seed,text,files"
config 300 300 300 1 true
turn "full, with old text allowed to go" "textbudget,files"
config 300 300 300 1000 false
turn "full, after a restart" "same,textsame,files"
echo "PART full-text COMPLETE" >> "$p/night.log"
pkill -f "$d/work.app"
home="$two/data"; stage="$d/pages.app"; most=5700
export RECALL_DATA_DIR="$home" RECALL_KEYCHAIN_SERVICE=invalid.recall.known-history-own KNOWN_HISTORY="$two"
echo '{"skipped":["accessibility","screenRecording","microphone"]}' > "$home/onboarding.json"
echo '{"paused":false,"callMode":false,"visualRecordEnabled":true}' > "$home/control.json"
config 300 300 300 1000 false
turn "own recordings, Delete Recent" "seed,delete:15,own$fix,files"
most=900
turn "own recordings, after a restart" "same,ownsame,files";;
esac
pkill -f "$d/Stage"; pkill -x Stage; pkill -x Pages; pkill caffeinate
security delete-generic-password -s invalid.recall.known-history > /dev/null 2>&1
rm -rf "$d"; echo "PART ${1:-short} COMPLETE" >> "$p/night.log"
exit 0
}
