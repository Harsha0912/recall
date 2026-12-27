#!/bin/bash
set -u -o pipefail
here=$(cd "$(dirname "$0")" && pwd); out=$1; mkdir -p "$out"; p=$(mktemp -d /private/tmp/start.XXXXXX)
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "Only for a GitHub Mac"; exit 2; }
echo "MAC macOS $(sw_vers -productVersion), Safari $(defaults read /Applications/Safari.app/Contents/Info CFBundleShortVersionString)"
swiftc -O "$here/look.swift" -o "$p/look" && swiftc -O "$here/hand.swift" -o "$p/hand" || exit 4
shot() { screencapture -x "$out/$1.png"; echo "$1: $("$p/look" "$out/$1.png")"; }
now() { perl -MTime::HiRes=time -e 'printf "%.2f", time'; }
open -a Safari https://example.com; sleep 15; shot 0-warm
for round in first second; do
  osascript -e 'tell application "Safari" to close every window' > /dev/null 2>&1; sleep 2
  began=$(now); open -a Safari https://recall-memory.com
  for i in $(seq 40); do title=$(osascript -e 'tell application "Safari" to name of front window' 2>/dev/null); case "$title" in *Recall*) break;; esac; sleep 0.1; done
  up=$(now); echo "$round: window titled after $(perl -e "printf '%.1f', $up - $began") s"
  shot "$round-1-at-0s"; sleep 1.6; shot "$round-2-at-2s"; sleep 2.6; shot "$round-3-at-5s"
  "$p/hand" scroll 500 400; sleep 1; shot "$round-4-small-scroll"; sleep 2; shot "$round-5-later"
  osascript -e 'tell application "Safari" to set bounds of front window to {20, 40, 940, 640}' 2>&1; sleep 1.5; shot "$round-6-resized"
  osascript -e 'tell application "Safari" to set miniaturized of front window to true' > /dev/null 2>&1; sleep 2; osascript -e 'tell application "Safari" to set miniaturized of front window to false' > /dev/null 2>&1; sleep 2; shot "$round-7-back-from-dock"
done
exit 0
