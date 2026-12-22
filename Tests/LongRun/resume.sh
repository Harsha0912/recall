#!/bin/bash
set -u -o pipefail
[ $# = 2 ] || { echo "Usage: Tests/LongRun/resume.sh COMMIT WORK_FOLDER"; exit 2; }
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
commit=$1 work=$2
here=$(cd "$(dirname "$0")" && pwd)
finish() { echo "LONG FINISHED $1 AT $(date +%s)"; exit "$1"; }
mkdir -p "$work/models" "$work/stage"
echo "START $(date +%s) MACOS $(sw_vers -productVersion)"
git clone -q --no-checkout "$(git -C "$here" rev-parse --show-toplevel)" "$work/app" && cd "$work/app" || finish 20
git cat-file -e "$commit^{commit}" 2>/dev/null || git fetch -q https://github.com/Harsha0912/recall.git "$commit" || finish 21
git -c advice.detachedHead=false checkout -q --detach "$commit" || finish 21
echo "APP $(git rev-parse HEAD) TOOLS $(git -C "$here" rev-parse HEAD)"
RECALL_SIGN_IDENTITY=- scripts/build-app.sh > "$work/build.log" 2>&1 || { grep error "$work/build.log" | head; tail -5 "$work/build.log"; finish 23; }
cp -R build/Recall.app "$work/Recall.app" || finish 23
/usr/bin/plutil -replace CFBundleIdentifier -string test.example.recall-resume "$work/Recall.app/Contents/Info.plist"
/usr/bin/codesign --force --sign - --identifier test.example.recall-resume --preserve-metadata=entitlements,flags,runtime "$work/Recall.app" 2>&1 | tail -1
/usr/bin/codesign --verify --deep --strict "$work/Recall.app" || finish 24
echo "BUILT $(date +%s)"
xcrun swiftc -O -swift-version 5 "$here/hands.swift" -o "$work/hands" 2>&1 | grep error: && finish 25
bundle="$work/stage/Voice.app/Contents"
mkdir -p "$bundle/MacOS"
xcrun swiftc -O -swift-version 5 "$here/player.swift" -o "$bundle/MacOS/Voice" 2>&1 | grep error: && finish 25
/usr/bin/plutil -create xml1 "$bundle/Info.plist"
for pair in "CFBundleIdentifier test.example.voice" "CFBundleName Voice" "CFBundleExecutable Voice" "CFBundlePackageType APPL"; do
    /usr/bin/plutil -insert "${pair% *}" -string "${pair#* }" "$bundle/Info.plist"
done
/usr/bin/python3 -B "$here/resume.py" "$work" 2>&1
finish $?
