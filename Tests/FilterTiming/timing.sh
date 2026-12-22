#!/bin/bash
set -u -o pipefail
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
work=$1
here=$(cd "$(dirname "$0")" && pwd)
echo "START $(date +%s) MACOS $(sw_vers -productVersion) CORES $(sysctl -n hw.ncpu)"
xcrun swiftc -O -swift-version 5 "$here/timing.swift" -o "$work/timing" 2>&1 | grep error:
"$work/timing" 2>&1
code=$?
echo "TOGETHER FINISHED $code AT $(date +%s)"
