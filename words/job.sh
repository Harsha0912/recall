#!/bin/bash
set -u -o pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "${GITHUB_ACTIONS:-}" = true ] && [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] && [ "$(id -un)" = runner ] || { echo ONLY_FOR_GITHUBS_OWN_MACS; exit 3; }
case "${1:-}" in english|multilingual) ;; *) echo WHICH_MODEL; exit 4 ;; esac
w=$(mktemp -d /private/tmp/recalljob.XXXXXXXX) || exit 20
echo "START $1, macOS $(sw_vers -productVersion), made-up speech, FluidAudio 0.18.3 as in Recall"
curl -fsSL -m 300 -o "$w/recall.zip" https://github.com/Harsha0912/recall/releases/download/v1.0.3/Recall-1.0.3.zip || { echo STOPPED_NOT_FETCHED; exit 21; }
echo "1e6f92c419b4b00eefa6c1e7b6a35a23d76cb4a617de90c328fbb0d904410618  $w/recall.zip" | shasum -a 256 -c --quiet || { echo STOPPED_OTHER_FILE; exit 22; }
/usr/bin/ditto -x -k "$w/recall.zip" "$w/app" || exit 23
app=$(ls -d "$w"/app/*.app | head -1)
/usr/bin/codesign --verify --deep --strict "$app" || { echo STOPPED_BAD_SIGNATURE; exit 24; }
swift build --package-path "$here" --scratch-path "$w/build" -c release > "$w/build.txt" 2>&1 || { tail -40 "$w/build.txt"; echo STOPPED_NOT_BUILT; exit 25; }
export RECALL_DATA_DIR="$w/data" RECALL_MODELS_DIR="$w/models" RECALL_KEYCHAIN_SERVICE=test.example.end-words
mkdir -p "$w/work"
/usr/bin/python3 -B "$here/end.py" "$w/work" "$w/build/release/end-words" "$app/Contents/MacOS/recall" "$1"
