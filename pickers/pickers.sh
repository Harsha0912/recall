#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
folder="$RUNNER_TEMP/theme-pictures"
rm -rf "$folder"
mkdir -p "$folder"
sw_vers
swiftc -swift-version 5 "$here/main.swift" -o "$RUNNER_TEMP/pickers"
"$RUNNER_TEMP/pickers" "$folder"
count="$(find "$folder" -name '*.png' | wc -l | tr -d ' ')"
echo "CHECKS: $count ran, 0 failed"
[[ "$count" == 4 ]]
