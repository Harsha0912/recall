#!/bin/bash
{
set -u -o pipefail
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
work=${1:?folder}
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$work"
echo "MACOS $(sw_vers -productVersion) CPUS $(sysctl -n hw.ncpu) TOOLS $(git -C "$here" rev-parse HEAD)"
xcrun swiftc -O -swift-version 5 "$here/probe.swift" -o "$work/probe" || exit 25
. "$here/browsers.sh"
parts=(safari=)
for name in firefox chrome edge; do
    binary=
    if fetch "$name"; then parts+=("$name=$binary"); else echo "NOT TRIED $name (no download)"; fi
done
/usr/bin/python3 -B "$here/windows.py" "$work" "${parts[@]}"
code=$?
/usr/bin/python3 -B "$here/states.py" "$work/watch.jsonl"
echo "SCRIPT ENDED $code"
exit "$code"
}
