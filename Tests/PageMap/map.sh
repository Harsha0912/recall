#!/bin/bash
set -u -o pipefail
[ $# = 2 ] || [ $# = 3 ] || { echo "Usage: Tests/PageMap/map.sh BROWSER EMPTY_FOLDER"; exit 2; }
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
browser=$1 work=$2
here=$(cd "$(dirname "$0")" && pwd)
finish() { echo "TOGETHER FINISHED $1 AT $(date +%s)"; exit "$1"; }
mkdir -p "$work" || finish 20
echo "START $(date +%s) MACOS $(sw_vers -productVersion) TOOLS $(git -C "$here" rev-parse HEAD)"
xcrun swiftc -O -swift-version 5 "$here/map.swift" -o "$work/tool" 2>&1 | grep error: && finish 25
. "$here/browsers.sh"
binary=/usr/bin/true
[ "$browser" = safari ] || fetch "$browser" || finish 26
/usr/bin/python3 -B "$here/map.py" "$work" "$browser" "$binary" ${3:+"$3"} 2>&1
finish $?
