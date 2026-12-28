set -u
export RECALL_CLOUD_JOB=1
began=$(date +%s); w="$OUT/w"; mkdir -p "$w"; src=$PWD
turn=$((RUN + ${SHIFT:-0})); steady=on; [ $((turn % 2)) = 1 ] || steady=off
cp "$TOOLS/remarks.json" "$w/remarks.json"
xcrun swiftc -swift-version 5 -O "$TOOLS/board.swift" -o "$w/board" > "$w/board.log" 2>&1 || { grep error: "$w/board.log" | head -20; echo "STOP the page program doesn't compile"; exit 31; }
echo "PAGE PROGRAM after $(($(date +%s) - began)) s, turn $turn, steady $steady"
/usr/bin/python3 -I - <<'P' || { echo "STOP patch"; exit 32; }
path = "Sources/RecallKeychain/KeychainKeyStore.swift"
text = open(path).read()
line = "    public func readKey(named name: KeyName) throws -> Data? {\n"
assert text.count(line) == 1
open(path, "w").write(text.replace(line, line + '        if service.hasPrefix("crashtest.") {\n            return Data((0..<32).map { UInt8(truncatingIfNeeded: $0 &+ name.rawValue.count) })\n        }\n'))
P
echo "TEST-ONLY MADE-UP KEY $(git diff --numstat | tr '\t' ' ')"
RECALL_SIGN_IDENTITY=- scripts/build-app.sh > "$w/build.log" 2>&1 || { grep error: "$w/build.log" | head -20; tail -5 "$w/build.log"; echo "STOP no build"; exit 33; }
cp -R build/Recall.app "$w/Recall.app"
/usr/bin/plutil -replace CFBundleIdentifier -string test.example.recall-demo "$w/Recall.app/Contents/Info.plist"
/usr/bin/codesign --force --sign - --identifier test.example.recall-demo --preserve-metadata=entitlements,flags,runtime "$w/Recall.app" 2>/dev/null
/usr/bin/codesign --verify --deep --strict "$w/Recall.app" || { echo "STOP signature"; exit 34; }
echo "BUILT $(git rev-parse HEAD) after $(($(date +%s) - began)) s"
safari() { pgrep -x Safari > /dev/null && echo "SAFARI OPEN $1" || echo "NO SAFARI $1"; }
safari "before the test"; pkill -9 -x Safari; sleep 1; safari "at the start"
cd "$w"
/bin/bash "$TOOLS/watch-recall.sh" "$OUT/watch" $((began + 1375 - $(date +%s))) > "$OUT/watch.txt" 2>&1 & watcher=$!
/usr/bin/caffeinate -d -i /usr/bin/python3 -B "$TOOLS/demo.py" "$w" "$steady" "$turn" $((began + 1270)) 2>&1
code=$?
safari "at the end"
echo "DEMO CODE $code after $(($(date +%s) - began)) s"
wait "$watcher"
cat "$OUT/watch.txt" | cut -c1-390 | tail -60
exit $code
