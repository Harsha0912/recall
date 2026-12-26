#!/bin/bash
set -u -o pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "${GITHUB_ACTIONS:-}" = true ] && [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] && [ "$(id -un)" = runner ] || { echo ONLY_FOR_GITHUBS_OWN_MACS; exit 3; }
case "${2:-}" in compare|lost|endings) ;; *) echo WHICH_PART; exit 5 ;; esac
case "${1:-}" in english|multilingual) ;; *) echo WHICH_MODEL; exit 4 ;; esac
w=$(mktemp -d /private/tmp/recalljob.XXXXXXXX) || exit 20
echo "START $1, macOS $(sw_vers -productVersion), made-up speech, FluidAudio 0.18.3 as in Recall"
swift build --package-path "$here" --scratch-path "$w/build" -c release > "$w/build.txt" 2>&1 || { tail -40 "$w/build.txt"; echo STOPPED_NOT_BUILT; exit 25; }
mkdir -p "$w/work"
/usr/bin/afconvert -f WAVE -d LEI16@16000 -c 1 "$here/clip-3.m4a" "$w/work/clip.wav" || exit 26
/usr/bin/afconvert -f WAVE -d LEI16@16000 -c 1 "$here/call.flac" "$w/work/call.wav" || exit 27
cp "$here/whole-mac-30s.wav" "$w/work/mac.wav" || exit 28
/usr/bin/python3 -B "$here/$2.py" "$w/work" "$w/build/release/end-words" "$1"
