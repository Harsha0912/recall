#!/bin/bash
set -u -o pipefail
[ $# = 2 ] || { echo "Usage: Tests/PageMap/marks.sh BROWSER EMPTY_FOLDER"; exit 2; }
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
browser=$1 work=$2 binary=
here=$(cd "$(dirname "$0")" && pwd)
finish() { echo "TOGETHER FINISHED $1 AT $(date +%s)"; exit "$1"; }
mkdir -p "$work" || finish 20
echo "START $(date +%s) MACOS $(sw_vers -productVersion) TOOLS $(git -C "$here" rev-parse HEAD)"
if [ "$browser" = safari ]; then
    echo "BROWSER safari $(/usr/bin/plutil -extract CFBundleShortVersionString raw /Applications/Safari.app/Contents/Info.plist)"
else
    . "$here/browsers.sh"
    fetch "$browser" || finish 26
    echo "BUNDLE $(/usr/bin/plutil -extract CFBundleIdentifier raw "$(dirname "$(dirname "$binary")")/Info.plist")"
fi
xcrun swiftc -O -swift-version 5 "$here/map.swift" -o "$work/tool" 2>&1 | grep error: && finish 25
/usr/bin/python3 -B "$here/marks.py" "$work" "$browser" "$binary" 2>&1
finish $?
