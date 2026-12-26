#!/bin/bash
set -u -o pipefail
commit=125a091feac9bfa201f4041394a008dcfb78f169
here=$(cd "$(dirname "$0")" && pwd)
part=${1:-}
case "$part" in anywhere|moved|endings) ;; *) echo WHICH_PART; exit 5 ;; esac
[ "${GITHUB_ACTIONS:-}" = true ] && [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] && [ "$(id -un)" = runner ] || { echo ONLY_FOR_GITHUBS_OWN_MACS; exit 3; }
w=$(mktemp -d /private/tmp/recalljob.XXXXXXXX) || exit 20
echo "START the published 1.0.3 and $commit, macOS $(sw_vers -productVersion)"
curl -fsSL -m 300 -o "$w/recall.zip" https://github.com/Harsha0912/recall/releases/download/v1.0.3/Recall-1.0.3.zip || { echo STOPPED_NOT_FETCHED; exit 21; }
echo "1e6f92c419b4b00eefa6c1e7b6a35a23d76cb4a617de90c328fbb0d904410618  $w/recall.zip" | shasum -a 256 -c --quiet || { echo STOPPED_OTHER_FILE; exit 22; }
/usr/bin/ditto -x -k "$w/recall.zip" "$w/app" || exit 23
app=$(ls -d "$w"/app/*.app | head -1)
/usr/bin/codesign --verify --deep --strict "$app" || { echo STOPPED_BAD_SIGNATURE; exit 24; }
mkdir -p "$w/code" "$w/work" && cd "$w/code" || exit 25
git init -q . && { git fetch -q --depth 1 https://github.com/Harsha0912/recall.git "$commit" || git fetch -q --depth 1 "https://github.com/$GITHUB_REPOSITORY.git" "$commit"; } || { echo STOPPED_NO_SOURCE; exit 26; }
git checkout -q --detach FETCH_HEAD && [ "$(git rev-parse HEAD)" = "$commit" ] || { echo STOPPED_OTHER_COMMIT; exit 27; }
swift build -c release --product recall > "$w/build.txt" 2>&1 || { tail -40 "$w/build.txt"; echo STOPPED_NOT_BUILT; exit 28; }
swift build --package-path "$here" --scratch-path "$w/reader" -c release > "$w/reader.txt" 2>&1 || { tail -40 "$w/reader.txt"; echo STOPPED_READER_NOT_BUILT; exit 32; }
echo "BUILT after $SECONDS s"
/usr/bin/afconvert -f WAVE -d LEI16@16000 -c 1 "$here/clip-3.m4a" "$w/work/clip.wav" || exit 29
/usr/bin/afconvert -f WAVE -d LEI16@16000 -c 1 "$here/call.flac" "$w/work/call.wav" || exit 30
/usr/bin/afconvert -f WAVE -d LEI16@16000 -c 1 "$here/kite.flac" "$w/work/kite.wav" || exit 33
cp "$here/whole-mac-30s.wav" "$w/work/mac.wav" || exit 31
export RECALL_DATA_DIR="$w/data" RECALL_MODELS_DIR="$w/models" RECALL_KEYCHAIN_SERVICE=test.example.lost-words
/usr/bin/python3 -B "$here/both.py" "$w/work" "$app/Contents/MacOS/recall" "$(swift build -c release --show-bin-path)/recall" "$part" "$w/reader/release/end-words"
