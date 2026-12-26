#!/bin/bash
set -uo pipefail
wanted="${1:-20}"
folder="$RUNNER_TEMP/theme-pictures"
rm -rf "$folder"
mkdir -p "$folder"
sw_vers
failed=0
defaults write com.apple.universalaccess reduceTransparency -bool false || echo "Reduce Transparency can't be switched off here."
defaults write -g AppleKeyboardUIMode -int 2
RECALL_THEME_KEYS="$folder" swift test --skip-build --no-parallel --filter '[./]aRealTabKeyReachesPlaySound[(/]' || failed=1
if [[ "$wanted" == 20 ]]; then
  RECALL_THEME_KEYS="$folder" swift test --skip-build --no-parallel --filter '[./]theThemePageFollowsTheDay[(/]' || failed=1
fi
[[ ! -f "$folder/notes.txt" ]] || cat "$folder/notes.txt"
echo
count="$(find "$folder" -name '*.png' | wc -l | tr -d ' ')"
[[ "$count" == "$wanted" ]] || { echo "Made $count pictures instead of $wanted."; failed=1; }
echo "CHECKS: $count ran, $failed failed"
exit "$failed"
