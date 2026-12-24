#!/bin/bash
set -u -o pipefail
[ "${GITHUB_ACTIONS:-}" = true ] && [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] || { echo "Only for GitHub's own Macs"; exit 2; }
part="$1"; app="$2/after/Recall.app"; shots="$3"; work="${4:?}"
recall="$app/Contents/MacOS/recall"; ui="$work/ui"; here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$work/data" "$work/models" "$shots"; touch "$work/summary.txt" "$work/reports.txt"
export RECALL_DATA_DIR="$work/data" RECALL_MODELS_DIR="$work/models" RECALL_KEYCHAIN_SERVICE=launchtry.throwaway
pid=""; failed=0; missing=""; left_out=""; quit_seen=0

step() { if [ "$2" = 0 ]; then echo "STEP ok: $1"; else echo "STEP FAILED: $1"; failed=1; fi; }
not_tested() { echo "NOT TESTED: $1"; missing="$1"; exit 0; }
questions() { "$ui" windows | grep -E "SecurityAgent|universalAccessAuthWarn|UserNotificationCenter|CoreServicesUIAgent" | sort; }
shot() { screencapture -x "$shots/$part-$1.png" 2>&1 | head -2; }
limit() { perl -e 'alarm shift; exec @ARGV' "$@"; }
reports() { ls -1 "$HOME/Library/Logs/DiagnosticReports" /Library/Logs/DiagnosticReports 2>/dev/null | grep -i recall | sort -u; }
finish() {
  code=$?
  trap - EXIT
  [ -n "$pid" ] && kill "$pid" 2>/dev/null
  pkill -x TextEdit; pkill -x afplay; pkill -x recall
  [ -n "$missing" ] || [ $quit_seen = 1 ] || [ "$code" != 0 ] || { echo "The part ended early"; code=1; }
  sleep 3
  listed=$(reports); all=$(comm -13 "$work/reports.txt" - <<<"$listed"); printf '%s\n' "$listed" > "$work/reports.txt"
  new=$(grep -E '\.(ips|crash)$' <<<"$all"); other=$(grep -vE '\.(ips|crash)$' <<<"$all")
  if [ -n "$other" ]; then
    echo "OTHER REPORTS, not crashes: $other"
    while read -r name; do
      cat "$HOME/Library/Logs/DiagnosticReports/$name" "/Library/Logs/DiagnosticReports/$name" 2>/dev/null \
        | grep -E '^(Event|Action taken|CPU|CPU limit|CPU used|Writes|Writes limit|Writes caused|Limit duration|Wakeups|Wakeups limit|Duration|Advisory levels|Command|Responsible):' | head -14 | cut -c1-200
    done <<<"$other"
  fi
  if [ -n "$new" ]; then
    echo "CRASH REPORTS: $new"; failed=1
    while read -r name; do
      cat "$HOME/Library/Logs/DiagnosticReports/$name" "/Library/Logs/DiagnosticReports/$name" 2>/dev/null \
        | grep -E '"(termination|exception|reasons)"|Library not loaded|Symbol not found' | head -5 | cut -c1-600
    done <<<"$new"
  fi
  [ "$code" = 0 ] && code=$failed
  if [ "$code" = 3 ] && [ $failed = 1 ]; then word="FAILED, then STOPPED because macOS asked something"
  elif [ "$code" = 3 ]; then word="STOPPED, macOS asked something"
  elif [ "$code" != 0 ]; then word="FAILED ($code)"
  elif [ -n "$missing" ]; then word="NOT TESTED: $missing"
  elif [ -n "$left_out" ]; then word="GOOD, but NOT TESTED: $left_out"
  else word=GOOD; fi
  echo "RESULT $part: $word" | tee -a "$work/summary.txt"
  exit "$code"
}
trap finish EXIT
asked() {
  [ "$(questions)" = "$(cat "$work/before.txt")" ] && return
  echo "STOPPED: macOS is asking something at: $1"; questions; shot asked; echo "macOS asked something in an earlier part" > "$work/stopped"; exit 3
}
running() { kill -0 "$pid" 2>/dev/null && return; echo "NOT RUNNING"; tail -20 "$work/app.log"; step "$1" 1; exit 1; }
status() {
  python3 -I - "$RECALL_DATA_DIR/app-status.json" "$1" <<'L'
import json, sys
try: s = json.load(open(sys.argv[1]))
except Exception as e: print("  STATUS none", e); sys.exit()
print("  " + sys.argv[2], {k: s.get(k) for k in ("pid", "state", "message", "accessibilityTrusted", "screenRecording", "microphone")})
for l in s.get("sources") or []: print("     ", l[:260])
L
}
start() { "$app/Contents/MacOS/RecallApp" >> "$work/app.log" 2>&1 & pid=$!; echo "  PID $pid"; sleep "$1"; asked "opening"; running "opens"; }
stop() {
  limit 20 "$recall" quit 2>&1 | head -3 | sed 's/^/  QUIT /'
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
  if kill -0 "$pid" 2>/dev/null; then echo "  STILL RUNNING, terminating"; kill "$pid"; sleep 2; step "quits" 1; else step "quits" 0; fi
  pid=""; quit_seen=1
}
note() { printf '%s\n' "$2" > "$work/$1.txt"; open -F -a TextEdit "$work/$1.txt"; sleep "$3"; asked "text $1"; }
unnote() { pkill -x TextEdit; rm -f "${work:?}"/note-*.txt; sleep 3; }
rows() {
  "$ui" pick "$pid" "Search Recall…" > /dev/null; sleep 2; "$ui" type "$pid" "" > /dev/null; sleep 2; "$ui" type "$pid" "$1" > /dev/null; sleep 4
  "$ui" tree "$pid" | grep -E ", (Keywords|Meaning)" | grep -i "$2"
}
none_for() {
  "$ui" pick "$pid" "Search Recall…" > /dev/null; sleep 2
  "$ui" type "$pid" "" > /dev/null; sleep 2; typed=$("$ui" type "$pid" "$1"); asked "search $1"
  [[ "$typed" == *" 0" ]] || { echo "  The search field took no text: $typed"; return 1; }
  for _ in $(seq 1 20); do
    sleep 3; seen=$("$ui" tree "$pid"); found=$(grep -E ", (Keywords|Meaning)" <<<"$seen")
    grep -qi "$1" <<<"$found" && { echo "  STILL THERE $1: $(grep -i "$1" <<<"$found" | head -1)"; return 1; }
    if grep -q "No matches" <<<"$seen"; then echo "  NONE $1: No matches"; return 0; fi
    if [ -n "$found" ] && ! grep -q ", Keywords" <<<"$found"; then echo "  NONE $1: only related by meaning"; return 0; fi
  done
  echo "  The search for $1 did not finish"; head -25 <<<"$seen"; return 1
}
question() {
  for _ in $(seq 1 8); do
    sleep 2; asked "delete"; seen=$("$ui" tree "$pid")
    grep -q "Delete the last 5 minutes?" <<<"$seen" && return 0
  done
  return 1
}
find_word() {
  for _ in $(seq 1 "${3:-6}"); do
    hit=$(rows "$1" "$2" | head -1); asked "search $1"
    [ -n "$hit" ] && { echo "  FOUND $1: $hit"; return 0; }
    sleep 12
  done
  echo "  NOT FOUND $1"; "$ui" tree "$pid" | head -25; return 1
}
near() {
  python3 -I - "$1" "$2" <<'T'
import re, sys, time
found = re.search(r"(\d{1,2}):(\d\d):(\d\d)\W*([AP]M)", sys.argv[1])
if not found: print("  no time in the label"); sys.exit(1)
h, m, s, half = int(found[1]) % 12, int(found[2]), int(found[3]), found[4]
want = time.localtime(int(sys.argv[2]))
apart = (h + (12 if half == "PM" else 0)) * 3600 + m * 60 + s - (want.tm_hour * 3600 + want.tm_min * 60 + want.tm_sec)
apart = (apart + 43200) % 86400 - 43200
print(f"  picture time is {apart} s after the text was opened"); sys.exit(not -2 <= apart <= 40)
T
}
picture() {
  label=""
  for _ in $(seq 1 24); do
    label=$("$ui" ident "$pid" "$1" | head -1); [ -n "$label" ] && break
    asked "picture"; sleep 5
  done
  echo "  PICTURE ${label:-none}"
  [ -n "$label" ]
}
memory() { top -l 1 -pid "$pid" -stats pid,mem 2>/dev/null | tail -1 | awk '{v=$2; u=v; gsub(/[^0-9.]/,"",v); if (u ~ /G/) v*=1024; if (u ~ /K/) v/=1024; printf "%d", v}'; }
clock() { python3 -I -c 'import datetime, sys; print("  CLOCK", datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3], sys.argv[1])' "$1"; }
voice() {
  say -o "$work/$2.aiff" "$1" || not_tested "this Mac can't make spoken words"
  [ "$(wc -c < "$work/$2.aiff")" -gt 50000 ] || not_tested "this Mac made an empty sound file"
  cp "$work/$2.aiff" "$shots/$part-$2.aiff"; echo "  SAYS $1"; afinfo "$work/$2.aiff" | grep "estimated duration" | sed 's/^/  SENTENCE /'
  afconvert -f WAVE -d LEI16@16000 -c 1 "$work/$2.aiff" "$work/$2.wav"; loud "the sentence $2 itself" "$work/$2.wav"
}
play() {
  local before result
  echo "  SENTENCE $1 STARTS $(date +%T)"; before=$(python3 -c 'import time; print(time.time())')
  (sleep 2; "$ui" sound | sed 's/^/    while playing: /') &
  limit 60 afplay "$work/$1.aiff"; result=$?
  python3 -I -c 'import sys, time; print(f"    PLAYER exit {sys.argv[2]}, took {time.time() - float(sys.argv[1]):.2f} s")' "$before" "$result"; clock "sentence $1 ended"
  [ $result = 0 ] || { stop; not_tested "this Mac can't play sound"; }
}
done_clips() { status now | sed -n 's/.*Transcription: \([0-9]*\) chunks transcribed.*/\1/p'; }
play_and_wait() {
  local had now
  had=$(done_clips); play "$1"; status "just after the sound" | grep "Audio:"; sleep 8; asked "sound"
  for _ in $(seq 1 48); do
    now=$(done_clips); [ "${now:-0}" -gt "${had:-0}" ] && break
    sleep 5; asked "waiting for the words"
  done
  if [ "${now:-0}" -gt "${had:-0}" ]; then clock "words saved, ${had:-0} clips before, $now now"; else clock "NO NEW WORDS in 4 minutes"; fi
  sleep 5
}
halves() {
  for _ in 1 2 3 4 5 6 7 8; do
    "$ui" pick "$pid" "Search Recall…" > /dev/null; sleep 2; "$ui" type "$pid" "newest" > /dev/null; sleep 2; "$ui" type "$pid" "" > /dev/null; sleep 5; asked "newest moments"
    "$ui" tree "$pid" | grep "AXButton~" | grep "System audio, " > "$work/lines.txt"
    grep -qi "$1" "$work/lines.txt" && grep -qi "$2" "$work/lines.txt" && return 0
    sleep 3
  done
  echo "  LINES FROM THE MAC'S SOUND:"; cat "$work/lines.txt"; return 1
}
no_model() {
  [ $failed = 0 ] || return
  local line; line=$(status now | grep "Transcription:")
  grep -qiE "failed.*(download|internet connection|network connection|offline|hostname|could not connect to the server|timed out)" <<<"$line" && { stop; not_tested "the speech model could not be downloaded: $line"; }
}
round() {
  local found=1 whole=1
  hear "$1" "$2" && found=0; halves "$3" "$4" && whole=0
  [ $found = 0 ] && [ $whole = 0 ] || no_model
  step "finds \"$2\" from the Mac's sound" $found; step "saves both halves of \"$2\"" $whole; written
  if [ $found = 1 ] || [ $whole = 1 ]; then
    echo "  THE SAME SENTENCE ONCE MORE"
    if hear "$1" "$2"; then echo "  second time: found"; else echo "  second time: not found"; fi
  fi
}
hear() {
  play_and_wait "$1"
  echo "  SEARCH STARTS $(date +%T)"; local found=1; find_word "$2" "System audio, .*$2" 5 && found=0; clock "search over"
  status after | grep -E "Audio:|Transcription:"; return $found
}
tool() {
  local most=$1 job result; shift
  limit "$most" "$recall" "$@" > "$work/tool.txt" 2>&1 & job=$!
  while kill -0 $job 2>/dev/null; do asked "recall $1"; sleep 2; done
  wait $job; result=$?; cut -c1-300 "$work/tool.txt" | grep -v "%" | head -20 | sed 's/^/    /'; return $result
}
loud() {
  python3 -I - "$1" "$2" <<'V'
import array, math, sys, wave
w = wave.open(sys.argv[2]); a = array.array("h", w.readframes(w.getnframes())); rate = w.getframerate()
db = lambda x: 20 * math.log10(max(x, 1) / 32768)
rms = math.sqrt(sum(v * v for v in a) / max(len(a), 1))
print(f"    LOUDNESS of {sys.argv[1]}: {len(a) / rate:.1f} s, average {db(rms):.1f} dB, loudest {db(max(map(abs, a), default=0)):.1f} dB")
V
}
written() {
  "$ui" pick "$pid" "Search Recall…" > /dev/null; sleep 2; "$ui" type "$pid" "" > /dev/null; sleep 5; asked "newest moments"
  "$ui" tree "$pid" > "$work/newest.txt"; echo "  NEWEST MOMENTS"; sed -n '/AXList~/,$p' "$work/newest.txt" | head -14; shot newest
  word=$(python3 -I - "$work/newest.txt" <<'W'
import re, sys
for line in open(sys.argv[1], errors="replace"):
    found = re.search(r"\d:\d\d\W*[AP]M, (.*)", line)
    if "AXButton~" in line and re.search(r"(System audio|Microphone|Mic), ", line) and found:
        words = sorted(re.findall(r"[A-Za-z]{4,}", found[1]), key=len)
        if words: print(words[-1]); break
W
)
  if [ -n "$word" ]; then
    "$ui" press "$pid" "Open moment" > /dev/null; sleep 4; asked "newest line"
    echo "  EXACT TIME $("$ui" ident "$pid" recall.search.time | head -1)"; "$ui" tree "$pid" | grep AXStaticText | head -14; shot line
    find_word "$word" "$word" 2; step "finds a word Recall wrote down: $word" $?
  else echo "  NO SPOKEN LINE among the newest moments"; fi
}
facts() {
  echo "  NEW SOUND FILES"; find "$RECALL_DATA_DIR/media" -type f -newer "$work/mark" -path "*audio*" -exec stat -f '    %z bytes, written %Sm, %N' -t '%H:%M:%S' {} + | sed "s|$RECALL_DATA_DIR/||" | head -20
  echo "  RECALL'S OWN SOUND LOG"; limit 90 log show --style compact --info --start "$began" --predicate 'process == "RecallApp" AND subsystem == "io.github.harsha0912.recall" AND (category == "audio" OR category == "transcription")' 2>/dev/null | cut -c1-300 | head -1500
}
delete_five() {
  "$ui" deep "$pid" "Last 5 Minutes…" | tee "$work/pressed.txt"
  if ! question; then
    echo "  No question yet, trying again through the open submenu"
    "$ui" cancel "$pid"; sleep 1
    "$ui" deep "$pid" "Last 5 Minutes…" "Delete Recent" | tee "$work/pressed-again.txt"
    if ! question; then
      shot no-question
      "$ui" cancel "$pid"; sleep 1; cat "$work/pressed.txt" "$work/pressed-again.txt" > "$work/both.txt"
      grep -q "^ENTRIES [1-9]" "$work/both.txt" || { stop; not_tested "the script couldn't open Recall's menu"; }
      if ! grep -q "^MISSING" "$work/both.txt" && ! grep -qE "^DEEP .* (0|-25204)$" "$work/both.txt"; then stop; not_tested "the script's press didn't reach Delete Recent"; fi
      step "Recall asks before deleting" 1; exit 1
    fi
  fi
  step "Recall asks before deleting" 0; shot question
  clock "DELETE PRESSED, its range is the 5 minutes before this"
  "$ui" press "$pid" "Delete"
  said=""
  for _ in $(seq 1 30); do
    sleep 2; seen=$("$ui" tree "$pid"); said=$(grep -E "Deletion result|could not delete|Deleted [0-9]|Removed [0-9]" <<<"$seen"); [ -n "$said" ] && break
  done
  clock "DELETE RESULT SEEN"
  echo "  SAID ${said:-nothing}"; shot result
  good=1; grep -qE "(Deleted|Removed) [0-9]" <<<"$said" && ! grep -q "could not delete" <<<"$said" && good=0; step "Recall says it deleted" $good
  "$ui" press "$pid" "OK"; sleep 2; running "runs after deleting"
}
used() { echo "  MINUTE $1 MEMORY_MB $(memory) RESIDENT_MB $(ps -o rss= -p "$pid" | awk '{printf "%d", $1 / 1024}') CPU_TIME $(ps -o time= -p "$pid" | tr -d ' ') DATA_MB $(du -sm "$work/data" | cut -f1)"; }

if pgrep -x RecallApp > /dev/null; then echo "Recall was still open from an earlier part, closing it"; pkill -x RecallApp; sleep 5; fi
if [ "$part" != first ]; then
  [ -e "$work/stopped" ] && not_tested "$(cat "$work/stopped")"
  [ -e "$work/opened" ] || not_tested "the first part didn't get far enough"
fi

case "$part" in
first)
  echo "MACOS $(sw_vers -productVersion) $(sw_vers -buildVersion) CPUS $(sysctl -n hw.ncpu) MEM_GB $(($(sysctl -n hw.memsize) / 1073741824))"
  codesign --verify --deep --strict "$app"; step "signature is whole" $?
  swiftc -O "$here/ui.swift" -o "$ui" 2>&1 | grep error:
  [ -x "$ui" ] || { echo "the test tool did not build" > "$work/stopped"; not_tested "the test tool did not build"; }
  reports > "$work/reports.txt"; questions > "$work/before.txt"
  trust=$("$ui" trust); echo "$trust"
  case "$trust" in "AX true SCREEN true"*) ;; *) echo "this Mac has not given the permissions" > "$work/stopped"; not_tested "this Mac has not given the permissions" ;; esac
  want=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app/Contents/Info.plist")
  got=$(limit 20 "$recall" version 2>&1 | head -5); same=1; [ "$got" = "$want" ] && same=0
  step "recall version says $want: $got" $same
  start 10; step "opens" 0; shot open
  lsof -p "$pid" 2>/dev/null | grep -o "/.*libswiftCompatibilitySpan.dylib" | sort -u | sed 's/^/  LOADED /'
  "$ui" press "$pid" "Start recording"; sleep 3; asked "start recording"; "$ui" press "$pid" "Done"; sleep 5
  running "keeps running after the first start"
  for word in marigold juniper; do
    date +%s > "$work/$word.when"; note "note-$word" "The purple $word lantern waits by the harbor." 12
    [ $word = marigold ] && sleep 52
  done
  shot text; status recording
  find_word marigold "marigold lantern"; step "finds the first text" $?; shot found
  find_word juniper "juniper lantern"; step "finds the second text" $?
  none_for walrus; step "finds nothing for a word that was never there" $?
  unnote; stop; quit_seen=0; start 12; status again
  find_word marigold "marigold lantern"; step "finds the first text after opening again" $?; shot found-again
  find_word juniper "juniper lantern"; step "finds the second text after opening again" $?
  running "still runs at the end"; stop; touch "$work/opened"
  ;;
picture)
  start 12; find_word marigold "marigold lantern"; step "finds the text" $?
  "$ui" press "$pid" "Open moment"; picture recall.search.frame; step "the moment shows its saved picture" $?
  near "$label" "$(cat "$work/marigold.when")"; step "the picture is from that time" $?
  shot moment; asked "moment"; running "still runs"; stop
  ;;
timeline)
  start 12
  for word in marigold juniper; do
    find_word "$word" "$word lantern"; step "finds $word" $?
    "$ui" press "$pid" "Show in Timeline"; picture recall.search.timeline.frame; step "Timeline opens with a picture for $word" $?
    near "$label" "$(cat "$work/$word.when")"; step "Timeline is at the time of $word" $?
    echo "  PLAYHEAD $("$ui" ident "$pid" recall.search.timeline.playhead | head -1)"; shot "$word"
    "$ui" press "$pid" "Back to search results"; sleep 2
  done
  asked "timeline"; running "still runs"; stop
  ;;
stay)
  caffeinate -d -i -t 1800 & awake=$!
  start 15; limit 20 "$recall" call-mode off | head -1; first=$pid; words=(alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima mike november oscar papa quebec romeo sierra tango)
  sleep 45; begin=$(memory); used 0; began=$(date +%s); n=0
  for word in "${words[@]}"; do
    n=$((n + 1)); unnote
    note "note-$word" "Page $n: the $word kettle stands on the kitchen table." 5; running "keeps running, minute $n"
    [ $((n % 5)) = 0 ] && { used $n; status "minute $n" | head -4; }
    left=$((began + n * 60 - $(date +%s))); [ $left -gt 0 ] && sleep $left
  done
  end=$(memory); used $n; status end; kill $awake 2>/dev/null; asked "long stay"
  echo "MEMORY start $begin MB, end $end MB, after $((($(date +%s) - began) / 60)) minutes"
  measured=1; [ "${begin:-0}" -gt 0 ] && [ "${end:-0}" -gt 0 ] && measured=0; step "memory was measured" $measured
  same=1; [ "$pid" = "$first" ] && kill -0 "$pid" && same=0; step "the same app ran all the time" $same
  state=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("state"))' "$work/data/app-status.json"); recording=1; [ "$state" = recording ] && recording=0
  step "still recording at the end" $recording
  for word in alpha juliet tango; do find_word "$word" "$word kettle"; step "finds $word" $?; done
  shot end; unnote; used "after searching"; stop
  ;;
delete)
  start 12; find_word marigold "marigold lantern"; step "finds the old text before" $?
  old=$(($(date +%s) - $(cat "$work/juniper.when"))); [ $old -lt 480 ] && sleep $((480 - old))
  note note-saffron "Saffron tickets for the night train are in the drawer." 15
  find_word saffron "saffron tickets"; step "finds the new text before" $?; unnote
  delete_five
  for round in now "after opening again"; do
    for word in marigold juniper; do find_word "$word" "$word lantern"; step "old $word is still there $round" $?; done
    none_for saffron; step "the deleted text is gone $round" $?
    [ "$round" = now ] && { stop; quit_seen=0; start 12; }
  done
  shot after; stop
  ;;
spoken)
  voice "The wooden bridge is open again. Many people walk across the wooden bridge." bridge
  touch "$work/mark"; began=$(date "+%Y-%m-%d %H:%M:%S")
  voice "This is the silver anchor part of the meeting. We talk about the silver anchor and then we stop." silver
  voice "Please open the kitchen window before dinner. The kitchen window has been closed all day." kitchen
  voice "The new train station opens on Monday. We will meet at the train station after lunch." train
  echo "  SPEECH MODEL FILES BEFORE"; du -sm "$HOME/Library/Application Support/FluidAudio/Models"/* 2>/dev/null | sed "s|$HOME/||; s/^/    MB /"
  start 12; limit 20 "$recall" call-mode on > "$work/call.txt" 2>&1; step "call mode turns on" $?; echo "  CALL MODE ON $(date +%T)"
  sleep 6; asked "call mode"; status before | grep -E "Audio:|Transcription:"
  round silver "silver anchor" "part of the meeting" "then we stop"
  round kitchen "kitchen window" "before dinner" "closed all day"
  round train "train station" "on Monday" "after lunch"
  echo "  OPENING SEARCH AGAIN"
  rows "wooden bridge" "wooden bridge" > /dev/null; asked "search before the sentence"; play_and_wait bridge
  if "$ui" tree "$pid" | grep -E ", (Keywords|Meaning)" | grep -qi "wooden bridge"; then echo "  the open search found it by itself"; else echo "  the open search still shows its old answer"; fi
  "$ui" press "$pid" "Close search"; sleep 3; "$ui" tree "$pid" > "$work/closed.txt"
  if grep -q "Search Recall~" "$work/closed.txt"; then echo "  the search window didn't close"; left_out="opening search again"; else
    "$ui" pick "$pid" "Search Recall…" | tail -1; sleep 4; asked "search opened again"; "$ui" tree "$pid" > "$work/again.txt"
    if ! grep -q "AXTextField~Search Recall" "$work/again.txt"; then
      echo "  search isn't open yet, asking once more"; "$ui" pick "$pid" "Search Recall…" | tail -1; sleep 5; asked "search opened again"; "$ui" tree "$pid" > "$work/again.txt"
    fi
    if grep -q "Search Recall~wooden bridge" "$work/again.txt"; then echo "  opened again with the words still there"; else echo "  opened again empty, typing the words once"; "$ui" type "$pid" "wooden bridge"; fi
    : > "$work/bridge.txt"
    for _ in $(seq 1 15); do
      sleep 3; "$ui" tree "$pid" | grep -E ", (Keywords|Meaning)" | grep -i "System audio, .*wooden bridge" > "$work/bridge.txt" && break
    done
    asked "search opened again"; shot again; head -2 "$work/bridge.txt"
    if [ -s "$work/bridge.txt" ]; then step "opening search again finds the new words" 0
    elif find_word "wooden bridge" "System audio, .*wooden bridge" 3; then step "opening search again finds the new words" 1
    else left_out="opening search again"; fi
  fi
  find_word "wooden bridge" "System audio, .*wooden bridge" 5; step "finds \"wooden bridge\" from the Mac's sound" $?
  halves "open again" "many people"; step "saves both halves of \"wooden bridge\"" $?
  written
  limit 20 "$recall" call-mode off | head -1; running "still runs"; stop; facts
  if [ $failed = 1 ]; then
    echo "  DOES THIS MAC PLAY SOUND NOW, recorded by Recall's own tool with its own data and key"
    (sleep 12; play silver) &
    RECALL_DATA_DIR="$work/data-tool" RECALL_KEYCHAIN_SERVICE=launchtry.tool tool 90 audio record --seconds 30 --stream system
    for id in $(sed -n 's/^id \([0-9]*\) .*/\1/p' "$work/tool.txt"); do
      RECALL_DATA_DIR="$work/data-tool" RECALL_KEYCHAIN_SERVICE=launchtry.tool tool 40 audio export "$id" --out "$work/clip-$id.m4a" > /dev/null
      afconvert -f WAVE -d LEI16@16000 -c 1 "$work/clip-$id.m4a" "$work/clip-$id.wav"; loud "$id" "$work/clip-$id.wav"
    done
  fi
  ;;
*) echo "Unknown part $part"; exit 2 ;;
esac
exit 0
