#!/bin/bash
set -u -o pipefail
[ "${GITHUB_ACTIONS:-}" = true ] && [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] || { echo "Only for GitHub's own Macs"; exit 2; }
apps="$1"; work="$2"; rounds="$3"; keep="$4"; starts="$5"; here=$(cd "$(dirname "$0")" && pwd); ui="$work/ui"; pid=""
mkdir -p "$work" "$keep"
trap '[ -n "$pid" ] && kill "$pid" 2>/dev/null; pkill -CONT -x TextEdit; pkill -x TextEdit' EXIT
now() { python3 -I -c 'import time; print(f"{time.time():.3f}")'; }
questions() { "$ui" windows | grep -E "SecurityAgent|universalAccessAuthWarn|UserNotificationCenter|CoreServicesUIAgent" | sort; }
quiet() { [ "$(questions)" = "$(cat "$work/before.txt")" ] || { echo "STOPPED: macOS is asking something"; questions; exit 3; }; }
say_event() { echo "EVENT $*" | tr ' ' '\t' >> "$keep/events.txt"; }
echo "MACOS $(sw_vers -productVersion) $(sw_vers -buildVersion) CPUS $(sysctl -n hw.ncpu)"
swiftc -O "$here/ui.swift" -o "$ui" 2>&1 | grep error:
frameworks="$apps/new/after/Recall.app/Contents/Frameworks"
clang -F "$frameworks" -framework SQLCipher -Wl,-rpath,"$frameworks" -o "$work/ties" "$here/ties.c"
clang -dynamiclib -framework Security -framework CoreFoundation -Wl,-needed_framework,Foundation -o "$work/key.dylib" "$here/key.c"
[ -x "$ui" ] && [ -x "$work/ties" ] && [ -e "$work/key.dylib" ] || { echo "STOPPED: a test tool did not build"; exit 3; }
trust=$("$ui" trust); echo "$trust"
case "$trust" in "AX true SCREEN true"*) ;; *) echo "STOPPED: this Mac has not given the permissions"; exit 3 ;; esac
echo "DISKS AT THE START $(ls /Volumes | tr '\n' ' ')"
for n in 1 2 3; do hdiutil create -quiet -size 8m -fs HFS+ -volname "Madeupdisk$n" "$work/disk$n.dmg" || { echo "STOPPED: no made-up disk"; exit 3; }; done
questions > "$work/before.txt"; began=$(date "+%Y-%m-%d %H:%M:%S"); shown=no
disks() {
  [ "$shown" = "$1" ] && return
  for n in 1 2 3; do
    if [ "$1" = yes ]; then hdiutil attach -quiet "$work/disk$n.dmg"; else hdiutil detach -quiet -force "/Volumes/Madeupdisk$n"; fi
  done
  shown=$1; sleep 5
}
key_of() {
  local said asking
  mkdir -p "$work/elsewhere"
  RECALL_DATA_DIR="$work/elsewhere" RECALL_KEYCHAIN_SERVICE="$2" DYLD_INSERT_LIBRARIES="$work/key.dylib" "$apps/$1/after/Recall.app/Contents/MacOS/RecallApp" > "$work/key.txt" 2>&1 & asking=$!
  for _ in $(seq 1 20); do kill -0 "$asking" 2>/dev/null || break; sleep 0.5; done
  if kill -0 "$asking" 2>/dev/null; then questions; kill "$asking"; echo "STOPPED: the key of $1 gave no answer"; exit 3; fi
  said=$(grep -m1 "^KEY " "$work/key.txt"); key=${said#KEY }
  [ ${#key} = 64 ] || { echo "STOPPED: no key from $1: $(head -c 300 "$work/key.txt")"; exit 3; }
}
prove() {
  local data="$work/prove-$1" service="lostpicture.throwaway.prove-$1" app="$apps/$1/after/Recall.app"
  mkdir -p "$data" "$work/models"
  echo '{"skipped":["accessibility","screenRecording","microphone"]}' > "$data/onboarding.json"
  export RECALL_DATA_DIR="$data" RECALL_MODELS_DIR="$work/models" RECALL_KEYCHAIN_SERVICE="$service"
  "$app/Contents/MacOS/RecallApp" >> "$work/app.log" 2>&1 & pid=$!
  sleep 12; quiet; "$app/Contents/MacOS/recall" quit > /dev/null 2>&1
  for _ in $(seq 1 25); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
  if kill -0 "$pid" 2>/dev/null; then echo "STOPPED: $1 did not quit"; exit 3; fi
  pid=""; key_of "$1" "$service"; quiet
  "$work/ties" "$data/recall.db" "$key" > "$work/prove.txt" || { echo "STOPPED: the history of $1 can't be read"; exit 3; }
  echo "PROVED $1: its own key, no question, history readable, $(wc -l < "$work/prove.txt" | tr -d ' ') rows"
}
text() {
  local round=$1 word=$2 how=$3 stay=$4 opened seen=""
  printf 'The purple %s lantern waits by the harbor.\n' "$word" > "$work/note-$word-$round.txt"
  opened=$(now); open -F -a TextEdit "$work/note-$word-$round.txt"
  for _ in $(seq 1 60); do "$ui" windows | grep -q "note-$word-$round" && { seen=$(now); break; }; sleep 0.1; done
  if [ "$how" = frozen ]; then sleep 0.3; pkill -STOP -x TextEdit; sleep 5; pkill -CONT -x TextEdit; fi
  sleep "$stay"; say_event text "$round" "$word" "$how" "$opened" "${seen:-none}"; quiet
}
one() {
  local round=$1 version=$2 with=$3 app="$apps/$2/after/Recall.app" data="$work/data-$1" service="lostpicture.throwaway.$1"
  disks "$with"; osascript -e 'tell application "Finder" to activate' > /dev/null 2>&1
  mkdir -p "$data" "$work/models"
  echo '{"hotKeys":{"pause":"","callMode":"","search":"","context":""},"server":{"enabled":false,"port":3949}}' > "$data/config.json"
  echo '{"skipped":["accessibility","screenRecording","microphone"]}' > "$data/onboarding.json"
  echo '{"paused":false,"visualRecordEnabled":true}' > "$data/control.json"
  export RECALL_DATA_DIR="$data" RECALL_MODELS_DIR="$work/models" RECALL_KEYCHAIN_SERVICE="$service"
  "$app/Contents/MacOS/RecallApp" >> "$work/app.log" 2>&1 & pid=$!
  for _ in $(seq 1 60); do
    python3 -I -c 'import json,sys; sys.exit(json.load(open(sys.argv[1])).get("state") != "recording")' "$data/app-status.json" 2>/dev/null && break; sleep 0.5
  done
  say_event round "$round" "$version" "$with" "$(now)" -; sleep 6; quiet
  text "$round" marigold natural 14; text "$round" juniper natural 14; text "$round" saffron frozen 10
  say_event closed "$round" "$version" "$with" "$(now)" -
  "$app/Contents/MacOS/recall" quit > /dev/null 2>&1
  for _ in $(seq 1 25); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
  if kill -0 "$pid" 2>/dev/null; then echo "ROUND $round $version did not quit"; kill "$pid"; sleep 2; fi
  pid=""; pkill -x TextEdit
  key_of "$version" "$service"; quiet
  "$work/ties" "$data/recall.db" "$key" > "$keep/rows-$round.txt" || echo "ROUND $round $version: the history can't be read"
  cp "$data/recall.db" "$keep/history-$round.db"; [ -e "$data/recall.db-wal" ] && cp "$data/recall.db-wal" "$keep/history-$round.db-wal"
  echo "ROUND $round $version disks=$with done"
}
for version in old new; do prove "$version"; done
for round in $(seq 1 "$rounds"); do
  pair=$(((round - 1) / 2)); first=$(((round - 1) % 2))
  if [ $((pair % 2)) = 0 ]; then with=no; else with=yes; fi
  if [ $((pair / 2 % 2)) = "$first" ]; then version=old; else version=new; fi
  [ "$starts" = old ] || { if [ $version = old ]; then version=new; else version=old; fi; }
  one "$round" "$version" "$with"
done
log show --style compact --info --start "$began" --predicate 'process == "RecallApp" AND subsystem == "io.github.harsha0912.recall" AND category != "audio"' 2>/dev/null | cut -c1-300 | head -3000 > "$keep/recall-log.txt"
python3 -I "$here/ties.py" "$keep" | sed '/THE RULES/,$d'
echo "REPEAT FINISHED 0 AT $(date +%s)"
