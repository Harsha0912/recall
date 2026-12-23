#!/bin/bash
{
set -u -o pipefail
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs."; exit 3; }
work=$1; days=$2; perday=$3; limit=$4
here=$(cd "$(dirname "$0")" && pwd); cd "$here/../.." || exit 20
began=$(date +%s)
lim() { local seconds=$1; shift; perl -e 'alarm shift; exec @ARGV' "$seconds" "$@"; }
finish() { echo "END $(date +%s) TOOK $(($(date +%s) - began)) CHECK_EXIT=$1"; exit 0; }
mkdir -p "$work/small" "$work/large" "$work/short" "$work/models"; chmod 700 "$work/small" "$work/large" "$work/short"
echo "MAC CPUS $(sysctl -n hw.ncpu) MEM_GB $(($(sysctl -n hw.memsize) / 1073741824)) FREE_GB $(df -g / | awk 'NR==2{print $4}') MAIN $(git rev-parse HEAD~1)"
xcrun swiftc -O -swift-version 5 "$here/eyes.swift" -o "$work/eyes" 2> "$work/eyes.log" || { grep error: "$work/eyes.log" | head; finish 26; }
"$work/eyes" access 1
mkdir -p "$work/Marks.app/Contents/MacOS"
printf '%s' '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>test.example.marks</string><key>CFBundleName</key><string>Marks</string><key>CFBundleExecutable</key><string>Marks</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>' > "$work/Marks.app/Contents/Info.plist"
xcrun swiftc -O -swift-version 5 "$here/marks.swift" -o "$work/Marks.app/Contents/MacOS/Marks" 2> "$work/marks-build.log" || { grep error: "$work/marks-build.log" | head; finish 26; }
codesign --force --sign - "$work/Marks.app" 2>&1 | tail -1
say -o "$work/speech.aiff" "$(for n in $(seq 1 90); do printf 'Sound mark %s. ' "$n"; done)"; afinfo "$work/speech.aiff" | grep "estimated duration"
lim 1200 swift build --disable-keychain -c release --scratch-path "$work/tool" -Xswiftc -enable-testing --product BigHistory < /dev/null > "$work/tool.log" 2>&1 || { grep error: "$work/tool.log" | sort -u | cut -c1-300 | head; finish 25; }
tool="$(swift build --disable-keychain -c release --scratch-path "$work/tool" -Xswiftc -enable-testing --show-bin-path)/BigHistory"
echo "TOOL BUILT $(($(date +%s) - began))"
printf '#!/bin/bash\nexec "%s" "$@"\n' "$tool" > "$work/maker"; chmod +x "$work/maker"
BIG_MODEL=small "$tool" "$work/small" "$days" "$perday" > "$work/small.log" 2>&1 & one=$!
BIG_MODEL=large "$tool" "$work/large" "$days" "$perday" > "$work/large.log" 2>&1 & two=$!
BIG_MODEL=small "$tool" "$work/short" 2 "$perday" > "$work/short.log" 2>&1 & three=$!
/usr/bin/python3 -I - <<'PATCH' || finish 24
p = "Sources/RecallKeychain/KeychainKeyStore.swift"
s = open(p).read()
line = "    public func readKey(named name: KeyName) throws -> Data? {\n"
assert s.count(line) == 1
open(p, "w").write(s.replace(line, line + '        if service.hasPrefix("invalid.recall.window") {\n            return Data((0..<32).map { UInt8(truncatingIfNeeded: $0 &+ name.rawValue.count) })\n        }\n'))
PATCH
RECALL_SIGN_IDENTITY=- lim 1500 scripts/build-app.sh < /dev/null > "$work/build.log" 2>&1 || { grep error: "$work/build.log" | head; tail -5 "$work/build.log"; finish 23; }
cp -R build/Recall.app "$work/Recall.app"
echo "APP BUILT $(($(date +%s) - began))"
for maker in $one $two $three; do wait $maker || { tail -5 "$work"/*.log | cut -c1-300; finish 27; }; done
grep -h GENERATED "$work"/{small,large,short}.log
for base in small large short; do
    printf '%s\n' '{"skipped":["accessibility","screenRecording","microphone"]}' > "$work/$base/onboarding.json"; chmod 600 "$work/$base/onboarding.json"
done; sync
echo "HISTORY READY $(($(date +%s) - began)) MB $(du -sm "$work/small" "$work/large" | cut -f1 | tr "\n" " ") FREE_GB $(df -g / | awk 'NR==2{print $4}')"
left=$((limit - ($(date +%s) - began)))
/usr/bin/python3 -B "$here/opening.py" "$work" "$left" 2>&1 | cut -c1-900
code=$?
pkill -x RecallApp; pkill -x Marks; pkill -x afplay
tail -3 "$work/mcp.log" | cut -c1-200
finish "$code"
}
