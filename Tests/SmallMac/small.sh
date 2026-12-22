#!/bin/bash
{
set -u -o pipefail
plan=$1
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
here=$(cd "$(dirname "$0")" && pwd)
top=$(git -C "$here" rev-parse --show-toplevel)
work=$(mktemp -d /private/tmp/smallmac.XXXXXXXX)
finish() { echo "CHECK_EXIT=$1 $(cat "$work"/tool.log "$work"/build.log 2>/dev/null | grep error: | sort -u | cut -c1-300 | head -4 | tr "\n" "|")"; exit "$1"; }
echo "START $(date +%s) CPUS $(sysctl -n hw.ncpu) MEM_GB $(($(sysctl -n hw.memsize) / 1073741824)) MACOS $(sw_vers -productVersion) MACHINE $(ioreg -rd1 -c IOPlatformExpertDevice | grep IOPlatformUUID | shasum -a 256 | cut -c1-12)"
echo "HEAD $(git -C "$top" rev-parse HEAD)"
df -g /private/tmp | tail -1 | awk '{print "DISK_FREE_GB " $4}'
git clone -q "$top" "$work/app" && cd "$work/app" || finish 20
began=$(date +%s)
RECALL_SIGN_IDENTITY=- scripts/build-app.sh < /dev/null > "$work/build.log" 2>&1 || { grep error "$work/build.log" | head; tail -5 "$work/build.log"; finish 23; }
cp -R build/Recall.app "$work/Recall.app"
app="$work/Recall.app"
/usr/bin/plutil -replace CFBundleIdentifier -string test.example.recall-small "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - --identifier test.example.recall-small --preserve-metadata=entitlements "$app" 2>&1 | tail -1
/usr/bin/codesign --verify --deep --strict "$app" || finish 24
echo "APP BUILT $(($(date +%s) - began))"
swift build --disable-keychain -c release -Xswiftc -enable-testing --product SmallMac < /dev/null > "$work/tool.log" 2>&1 || { grep error: "$work/tool.log" | sort -u | cut -c1-300 | head; finish 25; }
cp .build/release/SmallMac "$work/tool"
cp -R .build/release/*.bundle .build/release/*.framework "$work/" 2>/dev/null
echo "TOOL BUILT $(($(date +%s) - began))"
xcrun swiftc -O -swift-version 5 "$here/hands.swift" -o "$work/hands" 2>&1 | grep error: && finish 26
xcrun clang -dynamiclib -framework Security -framework CoreFoundation "$here/key.c" -o "$work/key.dylib" || finish 27
for pair in "Meeting meeting" "Editor editor"; do
    bundle="$work/${pair% *}.app/Contents"
    mkdir -p "$bundle/MacOS" "$bundle/Resources"
    cp "$work/hands" "$bundle/MacOS/${pair% *}"
    /usr/bin/plutil -create xml1 "$bundle/Info.plist"
    /usr/bin/plutil -insert CFBundleIdentifier -string "test.example.${pair#* }" "$bundle/Info.plist"
    /usr/bin/plutil -insert CFBundleName -string "${pair% *}" "$bundle/Info.plist"
    /usr/bin/plutil -insert CFBundleExecutable -string "${pair% *}" "$bundle/Info.plist"
    /usr/bin/plutil -insert CFBundlePackageType -string APPL "$bundle/Info.plist"
done
for n in 1 2 3 4; do
    /usr/bin/say -o "$work/Meeting.app/Contents/Resources/$n.aiff" "We should review the budget on Thursday. The delivery is late again, so the launch moves. Can you check the numbers before the meeting? Nobody answered the survey we sent in June. Let us compare both offers and decide next week. The travel plan still needs a hotel, number $n."
done
/usr/bin/afconvert -f WAVE -d LEI16@16000 -c 1 "$work/Meeting.app/Contents/Resources/1.aiff" "$work/voice.wav"
/usr/bin/python3 -B "$here/small.py" "$work" "$plan" 2>&1
finish $?
}
