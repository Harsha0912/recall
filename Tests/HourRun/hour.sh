#!/bin/bash
set -u -o pipefail
[ $# = 3 ] || [ $# = 4 ] || { echo "Usage: Tests/HourRun/hour.sh COMMIT PLAN WORK_FOLDER, plans: launch launch-r launch-sound launch-smoke smoke short again why speech full full-r, or with a fourth COMMIT_BEFORE: pair pair-r count"; exit 2; }
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
commit=$1 plan=$2 work=$3
here=$(cd "$(dirname "$0")" && pwd)
finish() { echo "HOUR FINISHED $1 AT $(date +%s)"; exit "$1"; }
mkdir -p "$work/models"
echo "START $(date +%s) CPUS $(sysctl -n hw.ncpu) MEM_GB $(($(sysctl -n hw.memsize) / 1073741824)) MACOS $(sw_vers -productVersion) MACHINE $(ioreg -rd1 -c IOPlatformExpertDevice | grep IOPlatformUUID | shasum -a 256 | cut -c1-12)"
git clone -q --no-checkout "$(git -C "$here" rev-parse --show-toplevel)" "$work/app" || finish 20
cd "$work/app" || finish 20
git cat-file -e "$commit^{commit}" 2>/dev/null || git fetch -q https://github.com/Harsha0912/recall.git "$commit" || finish 21
if [ $# = 4 ]; then
    git cat-file -e "$4^{commit}" 2>/dev/null || git fetch -q https://github.com/Harsha0912/recall.git "$4" || finish 21
    git -c advice.detachedHead=false checkout -q --detach "$4" || finish 21
    RECALL_SIGN_IDENTITY=- scripts/build-app.sh > "$work/build.log" 2>&1 || { grep error "$work/build.log" | head; finish 23; }
    mkdir -p "$work/before" && cp -R build/Recall.app "$work/before/Recall.app" || finish 23
    /usr/bin/plutil -replace CFBundleIdentifier -string test.example.recall-hour "$work/before/Recall.app/Contents/Info.plist"
    /usr/bin/codesign --force --sign - --identifier test.example.recall-hour --preserve-metadata=entitlements,flags,runtime "$work/before/Recall.app" 2>&1 | tail -1
    /usr/bin/codesign --verify --deep --strict "$work/before/Recall.app" || finish 24
    echo "BEFORE $(git rev-parse HEAD)"
fi
git -c advice.detachedHead=false checkout -q --detach "$commit" || finish 21
echo "APP $(git rev-parse HEAD) TOOLS $(git -C "$here" rev-parse HEAD)"
began=$(date +%s)
RECALL_SIGN_IDENTITY=- scripts/build-app.sh > "$work/build.log" 2>&1 || { grep error "$work/build.log" | head; tail -5 "$work/build.log"; finish 23; }
app="$work/app/build/Recall.app"
/usr/bin/plutil -replace CFBundleIdentifier -string test.example.recall-hour "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - --identifier test.example.recall-hour --preserve-metadata=entitlements,flags,runtime "$app" 2>&1 | tail -1
/usr/bin/codesign --verify --deep --strict "$app" || finish 24
echo "BUILD SECONDS $(($(date +%s) - began)) ID $(/usr/bin/plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")"
xcrun swiftc -O -swift-version 5 "$here/hour.swift" -o "$work/hour" 2>&1 | grep error: && finish 25
bundle="$work/Meeting.app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Resources"
cp "$work/hour" "$bundle/MacOS/Meeting"
/usr/bin/plutil -create xml1 "$bundle/Info.plist"
for pair in "CFBundleIdentifier test.example.meeting" "CFBundleName Meeting" "CFBundleExecutable Meeting" "CFBundlePackageType APPL"; do
    /usr/bin/plutil -insert "${pair% *}" -string "${pair#* }" "$bundle/Info.plist"
done
n=0
for voice in Samantha Daniel Karen Samantha Daniel Karen; do
    n=$((n + 1))
    /usr/bin/python3 -I -c "import random; r = random.Random($n); print(' '.join(r.choice(['We should review the budget on Thursday.', 'I sent the contract back this morning.', 'The delivery is late again, so the launch moves.', 'Can you check the numbers before the meeting?', 'Our designer finished the new search page.', 'Nobody answered the survey we sent in June.', 'Let us compare both offers and decide next week.', 'The travel plan still needs a hotel.']) for _ in range(14)))" > "$work/voice.txt"
    /usr/bin/say -v "$voice" -f "$work/voice.txt" -o "$bundle/Resources/$n.aiff" || /usr/bin/say -f "$work/voice.txt" -o "$bundle/Resources/$n.aiff"
done
/usr/bin/afconvert -f WAVE -d LEI16@16000 -c 1 "$bundle/Resources/1.aiff" "$work/voice.wav"
echo "VOICES $(ls "$bundle/Resources" | wc -l | tr -d ' ') BYTES $(cat "$bundle"/Resources/*.aiff | wc -c | tr -d ' ')"
/usr/bin/python3 -B "$here/run.py" "$work" "$app" "$commit" "$plan" 2>&1
finish $?
