#!/bin/bash
set -u -o pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "${GITHUB_ACTIONS:-}" = true ] && [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] && [ "$(id -un)" = runner ] || { echo ONLY_FOR_GITHUBS_OWN_MACS; exit 3; }
case "${2:-}" in compare|lost|endings|sure) ;; *) echo WHICH_PART; exit 5 ;; esac
case "${1:-}" in english|multilingual) ;; *) echo WHICH_MODEL; exit 4 ;; esac
w=$(mktemp -d /private/tmp/recalljob.XXXXXXXX) || exit 20
echo "START $1, macOS $(sw_vers -productVersion), made-up speech, FluidAudio 0.18.3 as in Recall"
swift build --package-path "$here" --scratch-path "$w/build" -c release > "$w/build.txt" 2>&1 || { tail -40 "$w/build.txt"; echo STOPPED_NOT_BUILT; exit 25; }
mkdir -p "$w/work"
/usr/bin/afconvert -f WAVE -d LEI16@16000 -c 1 "$here/clip-3.m4a" "$w/work/clip.wav" || exit 26
/usr/bin/afconvert -f WAVE -d LEI16@16000 -c 1 "$here/call.flac" "$w/work/call.wav" || exit 27
cp "$here/whole-mac-30s.wav" "$w/work/mac.wav" || exit 28
reader="$w/build/release/end-words"
echo "BUILT after $SECONDS s"

load() {
    local began=$SECONDS pid
    "$reader" "$1" < /dev/null > "$w/load.txt" 2>&1 &
    pid=$!
    case "$pid" in ''|*[!0-9]*|0|1) echo STOPPED_NO_NUMBER; exit 31 ;; esac
    while [ $((SECONDS - began)) -lt 240 ] && jobs -r -p | grep -qx "$pid"; do sleep 1; done
    if jobs -r -p | grep -qx "$pid"; then
        echo "HANGS after $((SECONDS - began)) s, processor time $(ps -o time= -p "$pid")"
        tail -5 "$w/load.txt"
        sudo -n /usr/bin/sample "$pid" 5 -file "$w/sample.txt" > /dev/null 2>&1
        sed -n '/^Call graph/,/^Total number/p' "$w/sample.txt" | cut -c1-200 | head -120
        ls -la "$HOME/Library/Application Support/FluidAudio/Models"/* 2>/dev/null | head -40
        kill -9 "$pid"
        wait "$pid" 2>/dev/null
        return 1
    fi
    wait "$pid"
    local code=$?
    echo "LOADED code $code after $((SECONDS - began)) s: $(tail -2 "$w/load.txt" | tr '\n' ' ')"
    [ "$code" = 0 ] && grep -q "READY\$" "$w/load.txt"
}

if ! load "$1"; then
    curl -fsSL -m 300 -o "$w/recall.zip" https://github.com/Harsha0912/recall/releases/download/v1.0.3/Recall-1.0.3.zip || { echo STOPPED_NOT_FETCHED; exit 21; }
    echo "1e6f92c419b4b00eefa6c1e7b6a35a23d76cb4a617de90c328fbb0d904410618  $w/recall.zip" | shasum -a 256 -c --quiet || { echo STOPPED_OTHER_FILE; exit 22; }
    /usr/bin/ditto -x -k "$w/recall.zip" "$w/app" || exit 23
    app=$(ls -d "$w"/app/*.app | head -1)
    /usr/bin/codesign --verify --deep --strict "$app" || { echo STOPPED_BAD_SIGNATURE; exit 24; }
    export RECALL_DATA_DIR="$w/data" RECALL_KEYCHAIN_SERVICE=test.example.lost-words
    /usr/bin/perl -e 'alarm 400; exec @ARGV' "$app/Contents/MacOS/recall" transcribe "$w/work/mac.wav" --no-speakers --json > "$w/first.txt" 2>&1
    echo "RECALL 1.0.3 read the piece, code $?, $SECONDS s after the start"
    load "$1" || { echo STOPPED_READER_HANGS; exit 30; }
fi
/usr/bin/python3 -B "$here/$2.py" "$w/work" "$reader" "$1"
