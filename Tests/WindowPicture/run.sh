#!/bin/bash
set -u -o pipefail
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d /private/tmp/windowpicture.XXXXXXXX)
echo "START MACOS $(sw_vers -productVersion) CORES $(sysctl -n hw.ncpu) HEAD $(git -C "$here" rev-parse HEAD)"
xcrun swiftc -O -swift-version 5 "$here/main.swift" -o "$work/probe" 2>&1 | grep error:
"$work/probe" 2>&1
code=$?
rm -rf "$work"
echo "CHECK_EXIT=$code"
