#!/bin/bash
set -u -o pipefail
[ "${GITHUB_ACTIONS:-}" = true ] && [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] || { echo "Only for GitHub's own Macs"; exit 2; }
[ ! -e /Applications/Recall.app ] && [ ! -e "$HOME/Library/Application Support/Recall" ] || { echo "Not a fresh Mac"; exit 3; }
app="$1"; export FILM_DIR="$2"; here=$(cd "$(dirname "$0")" && pwd); p="$RUNNER_TEMP/open"; mkdir -p "$p" "$FILM_DIR/pics"
echo "MACOS $(sw_vers -productVersion) $(sw_vers -buildVersion)"
/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' -c 'Print LSUIElement' "$app/Contents/Info.plist"
swiftc -O -swift-version 5 "$here/first-open.swift" -o "$p/first-open" 2>&1 | grep error:
[ -x "$p/first-open" ] || exit 4
mv "$app" "$p/Recall.app"
caffeinate -dimsu & awake=$!
killall NotificationCenter 2>/dev/null; sleep 2
"$p/first-open" "$p/Recall.app" io.github.harsha0912.recall > "$p/out.txt" 2>&1 & run=$!
( sleep 780; kill "$run" 2>/dev/null && echo "TIME LIMIT" >> "$p/out.txt" ) & guard=$!
wait "$run"; code=$?; kill "$guard" "$awake" 2>/dev/null
cut -c1-900 "$p/out.txt"; pkill -x RecallApp
ls "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | grep -i '^Recall' | sed 's/^/CRASH /'
echo "ENDED $code"; exit "$code"
