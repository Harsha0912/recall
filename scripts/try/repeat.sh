#!/bin/bash
set -u -o pipefail
[ "${GITHUB_ACTIONS:-}" = true ] && [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] || { echo "Only for GitHub's own Macs"; exit 2; }
apps="$1"; work="$2"; rounds="$3"; keep="$4"; here=$(cd "$(dirname "$0")" && pwd); ui="$work/ui"; pid=""
mkdir -p "$work" "$keep"
trap '[ -n "$pid" ] && kill "$pid" 2>/dev/null; pkill -CONT -x TextEdit; pkill -x TextEdit' EXIT
madeup=$(printf '5a%.0s' {1..32})
now() { python3 -I -c 'import time; print(f"{time.time():.3f}")'; }
questions() { "$ui" windows | grep -E "SecurityAgent|universalAccessAuthWarn|UserNotificationCenter|CoreServicesUIAgent" | sort; }
quiet() { [ "$(questions)" = "$(cat "$work/before.txt")" ] || { echo "STOPPED: macOS is asking something"; questions; exit 3; }; }
say_event() { echo "EVENT $*" | tr ' ' '\t' >> "$keep/events.txt"; }
echo "MACOS $(sw_vers -productVersion) $(sw_vers -buildVersion) CPUS $(sysctl -n hw.ncpu)"
swiftc -O "$here/ui.swift" -o "$ui" 2>&1 | grep error:
frameworks="$apps/new/after/Recall.app/Contents/Frameworks"
clang -F "$frameworks" -framework SQLCipher -Wl,-rpath,"$frameworks" -o "$work/ties" "$here/ties.c"
[ -x "$ui" ] && [ -x "$work/ties" ] || { echo "STOPPED: a test tool did not build"; exit 3; }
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
  security add-generic-password -A -a database-key -s "$service" -X "$madeup" || { echo "STOPPED: no made-up key"; exit 3; }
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
  "$work/ties" "$data/recall.db" "$madeup" > "$keep/rows-$round.txt" || echo "ROUND $round $version: the history can't be read"
  cp "$data/recall.db" "$keep/history-$round.db"; [ -e "$data/recall.db-wal" ] && cp "$data/recall.db-wal" "$keep/history-$round.db-wal"
  echo "ROUND $round $version disks=$with done"
}
for round in $(seq 1 "$rounds"); do
  pair=$(((round - 1) / 2)); first=$(((round - 1) % 2))
  if [ $((pair % 2)) = 0 ]; then with=no; else with=yes; fi
  if [ $((pair / 2 % 2)) = "$first" ]; then version=old; else version=new; fi
  one "$round" "$version" "$with"
done
log show --style compact --info --start "$began" --predicate 'process == "RecallApp" AND subsystem == "io.github.harsha0912.recall" AND category != "audio"' 2>/dev/null | cut -c1-300 | head -3000 > "$keep/recall-log.txt"
python3 -I "$here/ties.py" "$keep"
echo "REPEAT FINISHED 0 AT $(date +%s)"
