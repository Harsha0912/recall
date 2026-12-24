#!/bin/bash
set -u -o pipefail
[ "${GITHUB_ACTIONS:-}" = true ] && [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] || { echo "Only for GitHub's own Macs"; exit 2; }
app="$1"; part="$2"; pics="$3"; p="$RUNNER_TEMP/ai-$part"; here=$(cd "$(dirname "$0")" && pwd)
case "$part" in connect|remote) ;; *) exit 64;; esac
mkdir -p "$p/data" "$p/models" "$pics"; chmod 700 "$p/data"
echo "MACOS $(sw_vers -productVersion) CPUS $(sysctl -n hw.ncpu)"
swiftc -swift-version 5 "$here/focus.swift" -o "$p/focus" > "$p/compile.txt" 2>&1 || { grep error: "$p/compile.txt" | head -20; exit 3; }
cp "$here/client.py" "$here/tailscale.py" "$p/"
echo "A made-up note." > "$p/note.txt"
for i in 1 2 3 4; do echo "Made-up page $i. The blue train leaves at noon, ticket $((i * 317))." > "$p/page-$i.txt"; done
echo '{"skipped":["accessibility","screenRecording","microphone"]}' > "$p/data/onboarding.json"
defaults write com.apple.TextEdit NSQuitAlwaysKeepsWindows -bool false
defaults write com.apple.TextEdit ApplePersistenceIgnoreState -bool true
killall NotificationCenter 2>/dev/null
service="invalid.recall.window.$part"
export RECALL_CLI="$app/Contents/MacOS/recall" RECALL_FOLDER="$p/data" RECALL_KEYCHAIN_SERVICE="$service" RECALL_MODELS_DIR="$p/models"
for word in pause resume; do RECALL_DATA_DIR="$p/data" "$RECALL_CLI" $word 2>&1 | head -2 | cut -c1-200; done
if [ "$part" = connect ]; then
  mkdir -p "$HOME/.local/bin" "$p/cx"
  curl -fsSL --max-time 240 -o "$p/cx.tgz" https://github.com/openai/codex/releases/latest/download/codex-aarch64-apple-darwin.tar.gz && tar -xzf "$p/cx.tgz" -C "$p/cx" && install -m 755 "$p"/cx/codex* "$HOME/.local/bin/codex"
  echo "CODEX $("$HOME/.local/bin/codex" --version 2>&1 | head -1 | cut -c1-80)"
  /usr/bin/python3 -I "$p/client.py" seed
fi
TOUR_SIZE=1280x800 "$p/focus" "$app" "$p/data" "$service" "$p/models" "$pics" "$part" "btn-$part" > "$p/out.txt" 2>&1 & drive=$!
( sleep 1500; kill "$drive" 2>/dev/null && echo "TIME LIMIT" >> "$p/out.txt" ) & guard=$!
wait "$drive"; code=$?; kill "$guard" 2>/dev/null
/usr/bin/python3 -I "$here/mask.py" < "$p/out.txt"
pkill -x RecallApp; pkill -x TextEdit
while security delete-generic-password -s "$service" > /dev/null 2>&1; do :; done
rm -rf "$HOME/.made-up-tailscale" /Applications/Tailscale.app /Applications/Claude.app
crashes=$(ls "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | grep -i '^Recall')
[ -z "$crashes" ] || { echo "CRASH FILES $crashes"; code=9; }
good=$(grep -c 'BTN ok' "$p/out.txt"); bad=$(grep -c 'BTN BAD' "$p/out.txt")
grep -q ' END good ' "$p/out.txt" || { echo "The test did not reach its end"; [ "$code" != 0 ] || code=4; }
[ "$bad" = 0 ] || [ "$code" != 0 ] || code=1
echo "RESULT $part: ok $good, bad $bad, exit $code"
exit "$code"
