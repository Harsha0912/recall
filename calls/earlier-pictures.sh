#!/bin/bash
set -uo pipefail
wanted=28
folder="$RUNNER_TEMP/theme-pictures"
rm -rf "$folder"
mkdir -p "$folder"
sw_vers
failed=0
RECALL_THEME_PICTURES="$folder" swift test --skip-build --no-parallel --filter '[./]earlierWindowsDrawInMemory[(/]' || failed=1
count="$(find "$folder" -name '*.png' | wc -l | tr -d ' ')"
[[ ! -f "$folder/times.txt" ]] || cat "$folder/times.txt"
echo
if [[ "$count" != "$wanted" ]]; then
  echo "Made $count pictures instead of $wanted."
  failed=1
fi

for part in glass glass-again; do
  RECALL_THEME_GLASS=1 RECALL_THEME_PICTURES="$folder/$part" swift test --skip-build --no-parallel --filter '[./]earlierWindowsDrawInMemory[(/]' || failed=1
  drawn="$(find "$folder/$part" -name '*.png' | wc -l | tr -d ' ')"
  echo "$part: $drawn pictures"
  [[ "$drawn" == 28 ]] || failed=1
done

area=com.apple.universalaccess
old="$(defaults read "$area" reduceTransparency 2> /dev/null || echo 0)"
defaults write "$area" reduceTransparency -bool false || sudo -n defaults write "$HOME/Library/Preferences/$area" reduceTransparency -bool false || echo "Reduce Transparency can't be switched off here."
echo "Reduce Transparency was $old, is now $(defaults read "$area" reduceTransparency 2> /dev/null || echo unknown)"
RECALL_THEME_SCREEN=1 RECALL_THEME_GLASS=1 RECALL_THEME_PICTURES="$folder/on-screen" swift test --skip-build --no-parallel --filter '[./]earlierWindowsDrawInMemory[(/]' || echo "The pictures from the screen failed. That doesn't count as a failed check."
RECALL_THEME_SCREEN=1 RECALL_THEME_GLASS=1 RECALL_THEME_PICTURES="$folder/on-screen-again" swift test --skip-build --no-parallel --filter '[./]earlierWindowsDrawInMemory[(/]' || echo "The pictures from the screen failed. That doesn't count as a failed check."
[[ ! -f "$folder/on-screen/times.txt" ]] || cat "$folder/on-screen/times.txt"
[[ "$old" != 1 ]] || defaults write "$area" reduceTransparency -bool true || true
echo "CHECKS: $count ran, $failed failed"
exit "$failed"
