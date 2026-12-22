#!/bin/bash
set -u -o pipefail
shard=$1
[ "$(uname -sm)" = 'Darwin arm64' ] || { echo "NOT_A_MAC"; exit 19; }
here=$(cd "$(dirname "$0")/.." && pwd)
p=$(mktemp -d /private/tmp/recalljob.XXXXXXXX)
rc=0
voiceseed=4
fail() { echo "FAIL $1"; rc=1; }
echo "START $(date +%s) CPUS $(sysctl -n hw.ncpu) MEM_GB $(($(sysctl -n hw.memsize) / 1073741824)) MACHINE $(ioreg -rd1 -c IOPlatformExpertDevice | grep IOPlatformUUID | shasum -a 256 | cut -c1-12) MACOS $(sw_vers -productVersion)"
git clone -q "$here" "$p/src" && cd "$p/src" || exit 20
git checkout -q --detach "$(git -C "$here" rev-parse HEAD)"
echo "HEAD $(git rev-parse HEAD)"
export PERF_DIR="$p/data" RECALL_MODELS_DIR="$p/models"
mkdir -p "$PERF_DIR" "$RECALL_MODELS_DIR"
fluid="$HOME/Library/Application Support/FluidAudio"
[ -e "$fluid" ] && had=1 || had=0
products="PerfHunt recall"
case "$shard" in peaks*|peakparts) products=PerfHunt;; esac
[ "$shard" = changed ] && products=PerfHunt
if [ "$shard" = air ]; then echo "SPEECH_MODELS_ALREADY_HERE $had"; had=1; products=PerfHunt; fi
s=$(date +%s)
for product in $products; do
  swift build --disable-keychain --cache-path "$p/cache" -c release -Xswiftc -enable-testing --product $product < /dev/null > "$p/build.log" 2>&1
  code=$?
  echo "BUILD $product EXIT $code SECONDS $(($(date +%s) - s))"
  [ $code -eq 0 ] || { grep -E 'error:|fatal' "$p/build.log" | cut -c1-400 | sort -u | head -30; fail build; break; }
done
b="$p/src/.build/release/PerfHunt"
cat > "$p/others.py" <<'PY'
import collections, sys
def read(path):
    found = {}
    for line in open(path, errors="replace"):
        part = line.split(None, 2)
        if len(part) < 3 or ":" not in part[1]: continue
        seconds = 0.0
        for piece in part[1].replace("-", ":").split(":"): seconds = seconds * 60 + float(piece)
        found[part[0]] = (seconds, part[2].strip().rsplit("/", 1)[-1])
    return found
before, after = read(sys.argv[1]), read(sys.argv[2])
total = collections.Counter()
for pid, (seconds, name) in after.items():
    old = before.get(pid)
    total[name] += seconds - (old[0] if old and old[1] == name else 0)
print("OTHER", " ".join(f"{n.replace(' ', '_')}={v:.2f}" for n, v in total.most_common(9) if v >= 0.05))
PY
r() {
  ps -axo pid,time,comm > "$p/a.txt"
  "$b" light "$@" < /dev/null > "$p/run.log" 2>&1 &
  local pid=$! code; ( sleep 1200; kill -9 $pid 2>/dev/null ) & local guard=$!
  wait $pid; code=$?
  kill $guard 2>/dev/null
  ps -axo pid,time,comm > "$p/b.txt"
  grep -E '^PERF' "$p/run.log" | grep -v 'PERF sum' | cut -c6-900
  /usr/bin/python3 -I "$p/others.py" "$p/a.txt" "$p/b.txt"
  [ "$code" -eq 0 ] || { echo "RUN $* EXIT $code"; tail -5 "$p/run.log" | cut -c1-300; fail run; }
}
voices() {
  /usr/bin/python3 -I - "$p" "$voiceseed" <<'PY'
import random, sys
r = random.Random(int(sys.argv[2]))
who = ["Priya", "Tom", "the vendor", "our designer", "the client", "Lena", "the finance team", "support"]
did = ["reviewed", "sent back", "approved", "questioned", "rewrote", "postponed", "explained", "forgot"]
what = ["the quarterly budget", "the launch plan", "the late invoice", "the new contract", "the search page", "the travel schedule", "the hiring notes", "the customer survey"]
why = ["because the numbers did not match", "after a long call on Thursday", "before the end of the week", "so we can decide in the spring", "while everyone else was travelling", "and asked for more detail", "but nobody wrote it down", "since the deadline moved again"]
for i in range(1, 37):
    lines = [f"{r.choice(who)} {r.choice(did)} {r.choice(what)} {r.choice(why)}." for _ in range(r.randint(2, 6))]
    open(f"{sys.argv[1]}/t{i:02d}.txt", "w").write(" ".join(lines))
PY
  local i=0 v n
  for v in Samantha Daniel Karen Fred Samantha Karen Daniel Fred Karen Samantha Fred Daniel Samantha Daniel Karen Fred Samantha Karen Daniel Fred Karen Samantha Fred Daniel Samantha Daniel Karen Fred Samantha Karen Daniel Fred Karen Samantha Fred Daniel; do
    i=$((i + 1)); n=$(printf %02d $i)
    /usr/bin/say -v $v -f "$p/t$n.txt" -o "$p/v$n.aiff" < /dev/null 2>&1 | head -2
  done
  echo "VOICES $(ls "$p"/v*.aiff | wc -l) BYTES $(cat "$p"/v*.aiff | wc -c)"
}
hogs=()
burn() { for _ in $(seq 1 "$1"); do yes > /dev/null & hogs+=($!); done; }
fill() { "$b" light hog "$1" > "$p/hog.log" 2>&1 & hogs+=($!); for _ in $(seq 1 60); do grep -q holds "$p/hog.log" && break; sleep 2; done; sysctl vm.swapusage | cut -c1-120; }
calm() { [ ${#hogs[@]} -gt 0 ] && { kill "${hogs[@]}" 2>/dev/null; wait "${hogs[@]}" 2>/dev/null; }; hogs=(); }
trap calm EXIT
if [ $rc -eq 0 ]; then
  r devices
  case "$shard" in
    parts)
      voices
      echo WARM; r engine "$p"/v*.aiff; r speakers one "$p"/v*.aiff; r check "$p"/v*.aiff
      for n in 1 2 3; do
        echo "ROUND $n"
        r engine "$p"/v*.aiff
        for at in 4 2 1; do r words $at 30 20 "$p"/v*.aiff; done
        r words 1 27.7 20 "$p"/v*.aiff
        r words 1 14.8 10 "$p"/v*.aiff
        r check "$p"/v*.aiff
        for how in one two shared; do r speakers $how "$p"/v*.aiff; done
      done;;
    ocrhelp)
      echo WARM; r ocronce 1
      for n in 1 2 3; do
        echo "ROUND $n"
        r ocronce 1; r ocronce 2; r ocronce 12; r ocronce 1 1470 240; r ocronce 12 1470 240; r ocronce 12 1470 120
      done
      r ocridle
      export MallocLargeCache=0; echo NO_LARGE_CACHE; r ocridle;;
    speechab)
      voiceseed=$((16#$(ioreg -rd1 -c IOPlatformExpertDevice | grep IOPlatformUUID | shasum -a 256 | cut -c1-7))); echo "VOICE_SEED $voiceseed"
      voices
      build_one() {
        git checkout -q --detach "$2" || { fail checkout; return; }
        swift build --disable-keychain --cache-path "$p/cache" -c release -Xswiftc -enable-testing --product PerfHunt < /dev/null > "$p/build.log" 2>&1 || { fail "build $1"; return; }
        mkdir -p "$p/$1"; cp -R .build/release/PerfHunt "$p/$1/PerfHunt"
        for x in .build/release/*.bundle .build/release/*.framework; do [ -e "$x" ] && cp -R "$x" "$p/$1/"; done
        echo "BUILT $1 $(git rev-parse HEAD) $(shasum -a 256 "$p/$1/PerfHunt" | cut -c1-16)"
      }
      build_one before 1d691fc062f5ebc238f8051c5e18722933e57562; build_one after a40381c57ceff4d39628a4bf0c46ebb00b3cb16f; cp -R "$p/before" "$p/again"
      if [ $rc -eq 0 ]; then
        w() { b="$p/$1/PerfHunt"; echo "WHO $1"; shift; r "$@" "$p"/v*.aiff; }
        echo WARM; w before engine
        echo COMPARE; for x in before after after before before after after before before after; do w $x engine; done
        echo SELF; for x in before again again before before again again before before again; do w $x engine; done
      fi;;
    callprof)
      voices
      r call 1 2 "$p"/v*.aiff
      for n in 1 2; do
        "$b" light call 5 2 "$p"/v*.aiff < /dev/null > "$p/run.log" 2>&1 & pid=$!
        sleep 40; /usr/bin/sample $pid 90 1 -file "$p/sample.txt" > /dev/null 2>&1; wait $pid
        grep -E '^PERF call_end' "$p/run.log" | cut -c6-500
        /usr/bin/python3 -I - "$p/sample.txt" <<'PY'
import collections, re, sys
idle = re.compile(r"mach_msg|__psynch|semaphore_wait|kevent|__workq_kernreturn|__ulock_wait|start_wqthread|nanosleep|__semwait|swtch_pri|_pthread_cond|mach_wait")
stack, busy, own = [], collections.Counter(), collections.Counter()
total = 0
nodes = []
for line in open(sys.argv[1], errors="replace"):
    if line.startswith("Total number in stack"): break
    m = re.match(r"^([ +!:|]*)(\d+) (.+?)  \(in ([^)]+)\)", line)
    if m: nodes.append((len(m[1]), int(m[2]), m[3][:120], m[4]))
for i, (depth, count, name, image) in enumerate(nodes):
    while stack and stack[-1][0] >= depth: stack.pop()
    kids = 0
    for d, c, _, _ in nodes[i + 1:]:
        if d <= depth: break
        if d == min((x[0] for x in nodes[i + 1:i + 2]), default=0): kids += c
    mine = max(0, count - kids)
    stack.append((depth, name + " [" + image + "]"))
    if mine and not idle.search(name):
        total += mine
        own[name + " [" + image + "]"] += mine
        for n in {n for _, n in stack}: busy[n] += mine
print("BUSY_SAMPLES", total)
for n, c in busy.most_common(400):
    if re.search(r"PerfHunt\]|CoreML|Audio|sqlite|SQL|Espresso|BNNS|MIL|crypto", n): print("INC", f"{100 * c / total:.1f}%", n)
    if c < total * 0.012: break
for n, c in own.most_common(25): print("OWN", f"{100 * c / total:.1f}%", n)
PY
      done;;
    calls)
      voices
      r call 1 2 "$p"/v*.aiff
      for n in 1 2; do for w in 4 1 1 4; do
        echo "WINDOWS $w"; PERF_NOWATCH=1 PERF_WINDOWS=$w r call 3 1 "$p"/v*.aiff
      done; done
      echo WATCHED; for w in 4 1; do echo "WINDOWS $w"; PERF_WINDOWS=$w r call 3 1 "$p"/v*.aiff; done;;
    changed)
      for n in 1 2 3; do echo "ROUND $n"; for scene in typing terminal counter corner edits newpage; do r changed $scene 21; done; done;;
    air)
      began=$(date +%s)
      voices
      echo WARM; r words 1 30 20 "$p"/v*.aiff
      for n in 1 2 3; do for at in 4 1; do r words $at 30 20 "$p"/v*.aiff; done; done
      r grow shipped 40 0 "$p"/v*.aiff
      for at in 4 1; do echo "WINDOWS $at"; PERF_WINDOWS=$at r backlog 60 "$p"/v*.aiff; done
      echo "MEASURED_FOR_SECONDS $(($(date +%s) - began))";;
    rows)
      voices
      for n in 1 2 3 4 5; do for at in 4 1; do
        echo "RUN $n WINDOWS $at"; PERF_ROWS="$p/rows-$at-$n.txt" PERF_WINDOWS=$at r backlog 80 "$p"/v*.aiff
      done; done
      for f in "$p"/rows-*.txt; do echo "DIFF $(basename "$f") $(diff "$p/rows-4-1.txt" "$f" | grep -c '^[<>]')"; diff "$p/rows-4-1.txt" "$f" | cut -c1-230 | head -14; done;;
    backlog)
      voices
      labels=a059cb54dce1aa8f8e451d1b3a1d5ad4545cd5c4
      cp -R .build/release/PerfHunt "$p/old-PerfHunt"
      git fetch -q https://github.com/Harsha0912/recall.git "$labels" && git checkout -q "$labels" -- Sources/RecallAudio/Engines/FluidDiarizer.swift
      swift build --disable-keychain --cache-path "$p/cache" -c release -Xswiftc -enable-testing --product PerfHunt < /dev/null > "$p/build.log" 2>&1 || { fail "build labels"; grep error: "$p/build.log" | head -5 | cut -c1-300; }
      cp -R .build/release/PerfHunt "$p/new-PerfHunt"
      if [ $rc -eq 0 ]; then
        for n in 1 2 3; do for w in old new; do
          cp -R "$p/$w-PerfHunt" "$b"; for at in 4 1; do echo "LABELS $w WINDOWS $at"; PERF_WINDOWS=$at r backlog 120 "$p"/v*.aiff; done
        done; done
      fi;;
    peakparts)
      voices
      for w in 4 1; do echo "WINDOWS $w"; PERF_BREAKDOWN=1 PERF_WINDOWS=$w r peaks 5 1 1 "$p"/v*.aiff; done;;
    peaks*)
      m=${shard#peaks}; m=${m:-28}
      voices
      echo WARM; r peaks 0.5 1 1 "$p"/v*.aiff
      ids=()
      for how in "4 1 1" "1 1 1" "4 1 2" "1 1 2" "4 6 1" "1 6 1"; do
        set -- $how
        PERF_WINDOWS=$1 "$b" light peaks "$m" "$2" "$3" "$p"/v*.aiff < /dev/null > "$p/peaks-$1-$2-$3.log" 2>&1 & ids+=($!)
      done
      ( sleep $((m * 60 + 700)); kill -9 "${ids[@]}" 2>/dev/null ) & guard=$!
      for id in "${ids[@]}"; do wait "$id" || fail "peaks $?"; done
      kill $guard 2>/dev/null
      for x in "$p"/peaks-*.log; do echo "FILE $(basename "$x")"; grep '^PERF' "$x" | cut -c6-1500; grep -q after_call "$x" || tail -4 "$x" | cut -c1-300; done;;
    grow)
      voices
      echo WARM; r grow shipped 2 0 "$p"/v*.aiff; r grow words 2 0 "$p"/v*.aiff
      r grow shipped 240 0 "$p"/v*.aiff
      r grow drained 240 0 "$p"/v*.aiff
      r grow words 240 0 "$p"/v*.aiff
      r grow shipped 30 8 "$p"/v*.aiff
      r grow drained 30 8 "$p"/v*.aiff
      export MallocLargeCache=0
      echo NO_LARGE_CACHE
      r grow shipped 80 0 "$p"/v*.aiff
      r grow drained 80 0 "$p"/v*.aiff
      r grow words 80 0 "$p"/v*.aiff;;
    ocr)
      echo WARM; r ocr shipped 3
      for n in 1 2 3; do
        echo "ROUND $n"
        for how in shipped pool english minimum fast; do r ocr $how 20; done
        r ocr shipped 60
        r ocr shipped 20 735 478
      done;;
    call)
      voices
      echo WARM; r call 1 2 "$p"/v*.aiff
      echo QUIET; r call 6 1 "$p"/v*.aiff
      echo BUSY; burn 12; r call 6 1 "$p"/v*.aiff
      echo BUSY_AND_FULL; fill 8000; r call 6 1 "$p"/v*.aiff; sysctl vm.swapusage | cut -c1-120; calm
      echo FAST; r call 12 6 "$p"/v*.aiff;;
  esac
fi
calm
[ "$had" -eq 1 ] || rm -rf "$fluid"
cd /
case "$p" in /private/tmp/recalljob.????????) rm -rf "$p";; esac
echo "END $(date +%s) CHECK_EXIT=$rc"
exit 0
