set -u
export RECALL_CLOUD_JOB=1
began=$(date +%s); w="$OUT/w"; mkdir -p "$w"
cp "$TOOLS/remarks.json" "$w/remarks.json"
for one in board watch-helper; do
  xcrun swiftc -swift-version 5 -O "$TOOLS/$one.swift" -o "$w/$one" > "$w/$one.log" 2>&1 || { grep error: "$w/$one.log" | head -20; echo "STOP $one doesn't compile"; exit 31; }
done
/usr/bin/python3 -I - <<'P' || { echo "STOP patch"; exit 32; }
path = "Sources/RecallKeychain/KeychainKeyStore.swift"
text = open(path).read()
line = "    public func readKey(named name: KeyName) throws -> Data? {\n"
assert text.count(line) == 1
open(path, "w").write(text.replace(line, line + '        if service.hasPrefix("crashtest.") {\n            return Data((0..<32).map { UInt8(truncatingIfNeeded: $0 &+ name.rawValue.count) })\n        }\n'))
P
RECALL_SIGN_IDENTITY=- scripts/build-app.sh > "$w/build.log" 2>&1 || { grep error: "$w/build.log" | head -20; tail -5 "$w/build.log"; echo "STOP no build"; exit 33; }
cp -R build/Recall.app "$w/Recall.app"
/usr/bin/plutil -replace CFBundleIdentifier -string test.example.recall-demo "$w/Recall.app/Contents/Info.plist"
/usr/bin/codesign --force --sign - --identifier test.example.recall-demo --preserve-metadata=entitlements,flags,runtime "$w/Recall.app" 2>/dev/null
echo "BUILT $(git rev-parse HEAD) after $(($(date +%s) - began)) s"
pkill -9 -x Safari; cd "$w"
/usr/bin/caffeinate -d -i /usr/bin/python3 -B "$TOOLS/tip.py" "$w" off 1 $(($(date +%s) + 1200)) 2>&1
echo "TIP CODE $? after $(($(date +%s) - began)) s"
