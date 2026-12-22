set -u
p=$1; older=facdf77992d5b5333d0228592c6f0760925a4b80
o="--disable-keychain --cache-path $p/cache"
lim() { perl -e 'my $t = shift; my $c = fork; if (!$c) { setpgrp(0, 0); exec @ARGV; exit 127 } my $late = 0; $SIG{ALRM} = sub { $late = 1; kill "KILL", -$c }; alarm $t; 1 until waitpid($c, 0) == $c; my $e = $?; print "TIME LIMIT $t SECONDS\n" if $late; exit($late ? 124 : $e & 127 ? 125 : $e >> 8)' "$@"; }
r=$p/result.txt; : > "$r"
say() { echo "$*" | tee -a "$r"; }
build() {
  cp proof/notes-$1/Notes.swift proof/probe/Notes.swift
  perl -0pi -e 's/(\n        \.executableTarget\(\n            name: "RecallTestHelper")/\n        .executableTarget(name: "NotesProbe", dependencies: ["RecallCore", "RecallKit", "RecallStorage"], path: "proof\/probe"),$1/' Package.swift
  say "TARGETS $(grep -c NotesProbe Package.swift)"
  s=$(date +%s)
  lim 1500 swift build $o --product NotesProbe > "$p/build-$1.log" 2>&1; code=$?
  say "BUILD $1 EXIT $code SECONDS $(($(date +%s) - s))"
  if [ $code -ne 0 ]; then sed $'s,\x1b\[[0-9;]*m,,g' "$p/build-$1.log" | grep -E 'error:|TIME LIMIT' | sort -u | cut -c1-300 | head -20 | tee -a "$r"; return 1; fi
  b=$(swift build $o --show-bin-path) && cp "$b/NotesProbe" "$b/probe-$1"
}
if build new; then
  mv Sources "$p/newer-sources" && git checkout -q "$older" -- Sources Package.swift
  if [ -e Sources/RecallStorage/MeetingNoteStore.swift ]; then say "FAIL older source has notes code"; else say "PASS older source has no notes code"; fi
  if build old; then
    mkdir -p "$p/history"
    for step in "new save" "old older" "new check"; do
      set -- $step; say "== $step"
      lim 60 "$b/probe-$1" "$2" "$p/history" 2>&1 | cut -c1-400 | tee -a "$r"
    done
  fi
fi
say "TOTAL PASS $(grep -c '^PASS' "$r") FAIL $(grep -c '^FAIL' "$r") STEPS $(grep -c '^STEP .* FAILURES 0$' "$r") OF 3"
mkdir "$p/small"; cp "$r" "$p/small/"; tar -C "$p/small" -cf "$p/all.tar" .
echo "FILE $(stat -f %z "$p/all.tar") $(shasum -a 256 "$p/all.tar" | cut -d' ' -f1)"
q=/private/tmp/notesproof; mkdir -p "$q"; rm -f "${q:?}"/*
base64 -i "$p/all.tar" | tr -d '\n' | split -b 14000 -a 2 - $q/x
n=0; for f in $q/x??; do n=$((n+1)); { echo "PART $n"; cat "$f"; echo; echo "ENDPART $n"; } > $q/$n.txt; done
echo "PARTS $n"
