#!/bin/bash
set -u -o pipefail
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "This opens windows. Only for cloud Macs."; exit 3; }
work=$1
here=$(cd "$(dirname "$0")" && pwd)
xcrun swiftc -O -swift-version 5 "$here/watch.swift" -o "$work/watch" 2>&1 | grep error:
for name in one two; do
    app="$work/$name.app/Contents"
    mkdir -p "$app/MacOS"
    printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>test.window.%s</string><key>CFBundleExecutable</key><string>Maker</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/></dict></plist>' "$name" > "$app/Info.plist"
    xcrun swiftc -O -swift-version 5 "$here/maker.swift" -o "$app/MacOS/Maker" 2>&1 | grep error:
    codesign -s - --force "$work/$name.app" 2>/dev/null
done
"$work/watch" "$work/one.app/Contents/MacOS/Maker" "$work/two.app/Contents/MacOS/Maker" ${2:-}
