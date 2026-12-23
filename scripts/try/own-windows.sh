#!/bin/bash
set -u -o pipefail
[ "${GITHUB_ACTIONS:-}" = true ] && [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] || { echo "Only for GitHub's own Macs"; exit 2; }
app="$1"; pics="$2"; p="$RUNNER_TEMP/own"; here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$p/data" "$p/models" "$pics"; chmod 700 "$p/data"
echo "MACOS $(sw_vers -productVersion) CPUS $(sysctl -n hw.ncpu) MEM_GB $(($(sysctl -n hw.memsize) / 1073741824))"
swiftc -O -swift-version 5 "$here/drive.swift" -o "$p/drive" > "$p/drive.log" 2>&1 || { grep error: "$p/drive.log" | head -20; exit 3; }
swiftc -swift-version 5 "$here/screen.swift" -o "$p/screen" && "$p/screen"
cp "$here/mcp.py" "$p/mcp.py"; echo "A made-up note." > "$p/note.txt"
defaults write com.apple.TextEdit NSQuitAlwaysKeepsWindows -bool false
defaults write com.apple.TextEdit ApplePersistenceIgnoreState -bool true
killall NotificationCenter 2>/dev/null
"$p/drive" "$app" "$p/data" invalid.recall.window.try "$p/models" "$pics" own btn-own > "$p/out.txt" 2>&1 & drive=$!
( sleep 1200; kill "$drive" 2>/dev/null && echo "TIME LIMIT" >> "$p/out.txt" ) & guard=$!
wait "$drive"; code=$?; kill "$guard" 2>/dev/null
cut -c1-1500 "$p/out.txt"
pkill -x RecallApp; pkill -x TextEdit
crashes=$(ls "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | grep -i '^Recall')
[ -z "$crashes" ] || { echo "CRASH FILES $crashes"; code=9; }
echo "SWITCH TEST ENDED $code"
exit "$code"
