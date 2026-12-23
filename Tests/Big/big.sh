#!/bin/bash
{
set -u -o pipefail
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs."; exit 3; }
work=$1; days=$2; perday=$3; rounds=$4; limit=$5
here=$(cd "$(dirname "$0")" && pwd); cd "$here/../.." || exit 20
began=$(date +%s)
lim() { local seconds=$1; shift; perl -e 'alarm shift; exec @ARGV' "$seconds" "$@"; }
finish() { echo "END $(date +%s) TOOK $(($(date +%s) - began)) CHECK_EXIT=$1"; exit 0; }
mkdir -p "$work/base" "$work/models"; chmod 700 "$work/base"
echo "MAC CPUS $(sysctl -n hw.ncpu) MEM_GB $(($(sysctl -n hw.memsize) / 1073741824)) FREE_GB $(df -g / | awk 'NR==2{print $4}') MAIN $(git rev-parse HEAD~1)"
xcrun swiftc -O -swift-version 5 "$here/eyes.swift" -o "$work/eyes" 2> "$work/eyes.log" || { grep error: "$work/eyes.log" | head; finish 26; }
"$work/eyes" access 1
lim 1200 swift build --disable-keychain -c release --scratch-path "$work/tool" -Xswiftc -enable-testing --product BigHistory < /dev/null > "$work/tool.log" 2>&1 || { grep error: "$work/tool.log" | sort -u | cut -c1-300 | head; finish 25; }
tool="$(swift build --disable-keychain -c release --scratch-path "$work/tool" -Xswiftc -enable-testing --show-bin-path)/BigHistory"
echo "TOOL BUILT $(($(date +%s) - began))"
"$tool" "$work/base" "$days" "$perday" > "$work/gen.log" 2>&1 & maker=$!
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
wait $maker || { tail -5 "$work/gen.log"; finish 27; }
grep -E "GENERATED|PLANTED|^day" "$work/gen.log"
printf '%s\n' '{"skipped":["accessibility","screenRecording","microphone"]}' > "$work/base/onboarding.json"
printf '%s\n' '{"paused":false,"visualRecordEnabled":false}' > "$work/base/control.json"
printf '%s\n' '{"transcriptionTier":"heavy","storage":{"budgetGB":1000,"textRetentionDays":3650},"audio":{"retentionDays":3650},"visualRecord":{"enabled":false}}' > "$work/base/config.json"
chmod 600 "$work/base/"*.json; sync
echo "HISTORY READY $(($(date +%s) - began)) MB $(du -sm "$work/base" | cut -f1) FREE_GB $(df -g / | awk 'NR==2{print $4}')"
left=$((limit - ($(date +%s) - began)))
/usr/bin/python3 -B "$here/big.py" "$work" "$left" "$rounds" "$([ "$days" -gt 60 ] && echo year || echo trial)" 2>&1 | cut -c1-600
code=$?
pkill -x RecallApp
tail -3 "$work/mcp.log" | cut -c1-200
finish "$code"
}
