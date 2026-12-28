{
exec < /dev/null
set -u -o pipefail
export RECALL_CLOUD_JOB=1
began=$(date +%s); last=$((began + 2250)); w="$OUT/work"
mkdir -p "$w/models"
cp "$TOOLS"/pages.swift "$TOOLS"/probe.py "$TOOLS"/key.py "$TOOLS"/watch-recall.sh "$TOOLS"/watch-helper.swift "$w/"
chmod +x "$w/watch-recall.sh"
xcrun swiftc -swift-version 5 "$w/pages.swift" -o "$w/pages" > "$w/pages.log" 2>&1 &
pages=$!
/usr/bin/python3 -B "$w/key.py" || { echo "KEY NOT SET"; exit 12; }
t=$(date +%s)
RECALL_SIGN_IDENTITY=- scripts/build-app.sh > "$w/build.log" 2>&1 || { echo "APP NOT BUILT"; grep -E "error|Error" "$w/build.log" | head -20; tail -15 "$w/build.log"; exit 13; }
wait "$pages" || { echo "PAGES NOT BUILT"; grep error "$w/pages.log" | head -20; exit 11; }
echo "APP BUILT after $(($(date +%s) - t)) s, version $(plutil -extract CFBundleShortVersionString raw build/Recall.app/Contents/Info.plist)"
say -o "$w/voice.aiff" "The model gets ready for the test."
afconvert -f WAVE -d LEI16@16000 -c 1 "$w/voice.aiff" "$w/voice.wav"
mkdir -p "$w/models"; t=$(date +%s)
RECALL_DATA_DIR="$w/warm" RECALL_MODELS_DIR="$w/models" RECALL_KEYCHAIN_SERVICE=invalid.recall.probe.warm perl -e 'alarm 400; exec @ARGV' build/Recall.app/Contents/MacOS/recall transcribe "$w/voice.wav" 2>&1 | tail -3
echo "MODEL READY after $(($(date +%s) - t)) s"
now=$(date +%s); span=1200
[ $((last - now)) -gt 150 ] || { echo "NO TIME LEFT"; exit 14; }
[ "$span" -le $((last - now - 40)) ] || span=$((last - now - 40))
"$w/watch-recall.sh" "$OUT/watch" "$span" > "$w/watch.txt" 2>&1 &
watch=$!
for i in $(seq 240); do grep -q "FREEZE WATCH" "$OUT/watch/watch.log" 2>/dev/null && break; sleep 1; done
/usr/bin/python3 -B "$w/probe.py" "$w" "$PWD/build/Recall.app" full "$last"
echo "PROBE EXIT $?"
wait "$watch"
cat "$w/watch.txt"
exit 0
}
