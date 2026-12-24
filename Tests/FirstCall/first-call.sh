#!/bin/bash
set -u -o pipefail
[ "${GITHUB_ACTIONS:-}" = true ] && [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] || { echo "Only for GitHub's own Macs"; exit 2; }
work=$1
here=$(cd "$(dirname "$0")" && pwd)
cd "$here/../.." || exit 3
finish() { echo "FIRST CALL FINISHED $1 AT $(date +%s)"; exit "$1"; }
mkdir -p "$work/models" "$work/data"
echo "START $(date +%s) MACOS $(sw_vers -productVersion) CPUS $(sysctl -n hw.ncpu) TOOLS $(git rev-parse HEAD)"
for try in 1 2 3 4; do
    swift package resolve > "$work/resolve.log" 2>&1 && break
    [ "$try" = 4 ] && { grep error: "$work/resolve.log" | head -5; finish 22; }
    sleep 30
done
RECALL_SIGN_IDENTITY=- scripts/build-app.sh > "$work/build.log" 2>&1 || { grep error: "$work/build.log" | head; tail -5 "$work/build.log"; finish 23; }
app="$work/Recall.app"
mv build/Recall.app "$app" || finish 23
/usr/bin/plutil -replace CFBundleIdentifier -string test.example.recall-first "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - --identifier test.example.recall-first --preserve-metadata=entitlements,flags,runtime "$app" 2>&1 | tail -1
/usr/bin/codesign --verify --deep --strict "$app" || finish 24
xcrun swiftc -O -swift-version 5 "$here/hands.swift" -o "$work/hands" 2>&1 | grep error: && finish 25
bundle="$work/Call.app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Resources"
cp "$work/hands" "$bundle/MacOS/Call"
/usr/bin/plutil -create xml1 "$bundle/Info.plist"
for pair in "CFBundleIdentifier test.example.longcall" "CFBundleName Call" "CFBundleExecutable Call" "CFBundlePackageType APPL"; do
    /usr/bin/plutil -insert "${pair% *}" -string "${pair#* }" "$bundle/Info.plist"
done
/usr/bin/say -v Samantha "We should review the budget on Thursday, and the delivery is late again, so the launch moves. Can you check the numbers before the meeting?" -o "$bundle/Resources/1.aiff"
/usr/bin/say -v Daniel "The lantern arrived today, but the bicycle is still missing. Somebody left a pencil and a violin in the kitchen, so please bring them back." -o "$bundle/Resources/2.aiff"
echo "BUILT, VOICES BYTES $(cat "$bundle"/Resources/*.aiff | wc -c | tr -d ' ')"
for program in Safari Terminal TextEdit; do pkill -x "$program"; done
/usr/bin/python3 -B "$here/servers.py" "$work" "$app"
finish $?
