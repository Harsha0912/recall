#!/bin/bash
{
set -u -o pipefail
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
here=$(cd "$(dirname "$0")" && pwd)
top=$(git -C "$here" rev-parse --show-toplevel)
work=$(mktemp -d /private/tmp/stranger.XXXXXXXX)
finish() { echo "CHECK_EXIT=$1"; echo "STRANGER FINISHED $1 $(date +%s)"; exit "$1"; }
echo "START $(date +%s) CPUS $(sysctl -n hw.ncpu) MEM_GB $(($(sysctl -n hw.memsize) / 1073741824)) MACOS $(sw_vers -productVersion)"
echo "HEAD $(git -C "$top" rev-parse HEAD) MAIN $(git -C "$top" rev-parse HEAD~1)"
xcrun swiftc -O -swift-version 5 "$here/eyes.swift" -o "$work/eyes" 2> "$work/eyes.log" || { grep error: "$work/eyes.log" | head -20; finish 26; }
"$work/eyes" access 1
xcrun clang -dynamiclib -framework Security -framework CoreFoundation "$here/key.c" -o "$work/key.dylib" || finish 27
/usr/bin/python3 -B "$here/stranger.py" "$work" check || finish 28
git clone -q "$top" "$work/app" && cd "$work/app" || finish 20
began=$(date +%s)
swift build --disable-keychain -c release -Xswiftc -enable-testing --product Stranger < /dev/null > "$work/tool.log" 2>&1 || { grep error: "$work/tool.log" | sort -u | cut -c1-300 | head; finish 25; }
cp .build/release/Stranger "$work/tool"
cp -R .build/release/*.bundle .build/release/*.framework "$work/" 2>/dev/null
echo "TOOL BUILT $(($(date +%s) - began))"
RECALL_SIGN_IDENTITY=- scripts/build-app.sh < /dev/null > "$work/build.log" 2>&1 || { grep error "$work/build.log" | head; tail -5 "$work/build.log"; finish 23; }
cp -R build/Recall.app "$work/Recall.app"
app="$work/Recall.app"
/usr/bin/plutil -replace CFBundleIdentifier -string test.example.recall-stranger "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - --identifier test.example.recall-stranger --preserve-metadata=entitlements "$app" 2>&1 | tail -1
/usr/bin/codesign --verify --deep --strict "$app" || finish 24
echo "APP BUILT $(($(date +%s) - began))"
/usr/bin/python3 -B "$here/stranger.py" "$work" "${1:-run}" 2>&1
finish $?
}
