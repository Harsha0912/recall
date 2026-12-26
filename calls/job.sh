#!/bin/bash
set -u -o pipefail
commit=$1 here=$(cd "$(dirname "$0")" && pwd)
[ "${RECALL_CLOUD_JOB:-}" = 1 ] && [ "${GITHUB_ACTIONS:-}" = true ] && [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] && [ "$(id -un)" = runner ] || { echo ONLY_FOR_GITHUBS_OWN_MACS; exit 3; }
w=$(mktemp -d /private/tmp/recalljob.XXXXXXXX) || exit 20
one="$here/one"
echo "START MACOS $(sw_vers -productVersion) COMMIT $commit"
[ ! -e /Applications/Recall.app ] || { echo STOPPED_A_RECALL_IS_THERE; exit 22; }
xcrun swiftc -O -swift-version 5 "$here/hands.swift" -o "$w/hands" 2> "$w/hands.log" || { grep error: "$w/hands.log"; echo STOPPED_HANDS; exit 25; }
mkdir -p "$one/Look.app/Contents/MacOS" "$one/voices"
cp "$one/look.plist" "$one/Look.app/Contents/Info.plist"
xcrun swiftc -O -swift-version 5 "$one/look.swift" -o "$one/Look.app/Contents/MacOS/Look" && codesign -f -s - "$one/Look.app" 2> /dev/null || { echo STOPPED_LOOK; exit 25; }
/usr/bin/python3 -I -B - "$one" <<'P' || { echo STOPPED_VOICES; exit 26; }
import json, pathlib, subprocess, sys
one = pathlib.Path(sys.argv[1])
spoken = json.loads((one / "spoken.json").read_text())
for part in [*spoken["openers"], *spoken["pieces"]]:
    file = one / "voices" / part["id"]
    subprocess.run(["/usr/bin/say", "-v", part["voice"], "-o", f"{file}.aiff", part["text"]], check=True, timeout=120)
    subprocess.run(["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@48000", "-c", "1", f"{file}.aiff", f"{file}.wav"], check=True, timeout=60)
P
git init -q "$w/src" && cd "$w/src" || exit 1
git fetch -q --depth 1 https://github.com/Harsha0912/recall.git "$commit" || git fetch -q --depth 1 "https://github.com/$GITHUB_REPOSITORY.git" "$commit" || { echo STOPPED_NO_SOURCE; exit 21; }
git -c advice.detachedHead=false checkout -q --detach FETCH_HEAD
[ "$(git rev-parse HEAD)" = "$commit" ] || { echo STOPPED_OTHER_COMMIT; exit 21; }
RECALL_SIGN_IDENTITY=- scripts/build-app.sh > "$w/build.log" 2>&1 || { grep error "$w/build.log" | head; echo STOPPED_NO_BUILD; exit 23; }
name=test.example.recall-any-call
cp -R build/Recall.app /Applications/Recall.app
/usr/bin/plutil -replace CFBundleIdentifier -string $name /Applications/Recall.app/Contents/Info.plist
/usr/bin/codesign --force --sign - --identifier $name --preserve-metadata=entitlements,flags,runtime /Applications/Recall.app 2> /dev/null
/usr/bin/codesign --verify --deep --strict /Applications/Recall.app || { echo STOPPED_BAD_SIGNATURE; exit 24; }
echo "MODEL $(RECALL_DATA_DIR="$w/d" RECALL_MODELS_DIR="$w/models" RECALL_KEYCHAIN_SERVICE=$name.model perl -e 'alarm 900; exec @ARGV' /Applications/Recall.app/Contents/MacOS/recall transcribe "$one/voices/main-00.wav" 2>&1 | tail -1 | cut -c1-200)"
sudo -n /usr/bin/xattr -cr "/Applications/Google Chrome.app"
/usr/bin/osascript -e "set volume with output muted"
(
    for _ in $(seq 1 1200); do
        pid=$(pgrep -f "^/Applications/Recall.app/Contents/MacOS/RecallApp " | head -1)
        if [ -n "$pid" ]; then
            said=$("$w/hands" press "$pid" "Record It" "Take Notes")
            case "$said" in PRESSED*) echo "STAND-IN FOR THE CLICK $said"; break ;; esac
        fi
        sleep 0.5
    done
) &
cd "$one"
( sleep 45; /usr/bin/python3 -I -B call.py run "$commit" 2>&1 | sed "s/^/SECOND START: /" ) &
/usr/bin/python3 -I -B call.py run "$commit"
echo "CALL ended with $?"
for _ in $(seq 1 120); do grep -qE ' END( |$)' result.txt && break; sleep 1; done
kill %1 2> /dev/null
cat result.txt; [ ! -f refused.txt ] || cat refused.txt
echo "LEFT $(ls -d /private/tmp/browser-call-* 2> /dev/null | wc -l | tr -d ' ') folders, $(pgrep -f '/Recall.app/Contents/MacOS/|/Google Chrome.app/Contents/MacOS/' | wc -l | tr -d ' ') programs"
grep -q ' RESULT ' result.txt
