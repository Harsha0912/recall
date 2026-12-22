#!/bin/bash
{
set -u -o pipefail
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs."; exit 3; }
work=$1; here=$(cd "$(dirname "$0")" && pwd); cd "$here/../.." || exit 20
lim() { local seconds=$1; shift; perl -e 'alarm shift; exec @ARGV' "$seconds" "$@"; }
finish() { echo "END $(date +%s) CHECK_EXIT=$1"; exit 0; }
mkdir -p "$work/data" "$work/models" "$work/pictures"; chmod 700 "$work/data"
/usr/bin/python3 -I - <<'PATCH' || finish 24
p = "Sources/RecallKeychain/KeychainKeyStore.swift"
s = open(p).read()
line = "    public func readKey(named name: KeyName) throws -> Data? {\n"
assert s.count(line) == 1
extra = '        if service.hasPrefix("invalid.recall.window") {\n            return Data((0..<32).map { UInt8(truncatingIfNeeded: $0 &+ name.rawValue.count) })\n        }\n'
open(p, "w").write(s.replace(line, line + extra))
p = "Package.swift"
s = open(p).read()
line = '        .testTarget(name: "RecallCoreTests", dependencies: ["RecallCore"]),\n'
assert s.count(line) == 1
target = '        .executableTarget(name: "DateMaker", dependencies: ["RecallStorage", "RecallCore"], path: "scripts/date_question/Maker", swiftSettings: [.swiftLanguageMode(.v5)]),\n'
open(p, "w").write(s.replace(line, target + line))
PATCH
xcrun swiftc -O -swift-version 5 "$here/drive.swift" -o "$work/drive" > "$work/drive.log" 2>&1 || { grep error: "$work/drive.log" | head; finish 25; }
echo "DRIVE built $(date +%s)"
RECALL_SIGN_IDENTITY=- lim 1500 scripts/build-app.sh < /dev/null > "$work/build.log" 2>&1 || { grep error: "$work/build.log" | head; tail -5 "$work/build.log"; finish 23; }
echo "APP built $(date +%s)"
lim 900 swift build -c release -Xswiftc -enable-testing --product DateMaker > "$work/maker.log" 2>&1 || { grep error: "$work/maker.log" | head; tail -5 "$work/maker.log"; finish 23; }
MAKER="$(swift build -c release -Xswiftc -enable-testing --show-bin-path)/DateMaker"; export MAKER
echo "MAKER built $(date +%s)"
"$MAKER" make "$work/data" || finish 26
echo "A made-up note" > "$work/note.txt"
killall NotificationCenter 2>/dev/null
lim 1500 "$work/drive" "$PWD/build/Recall.app" "$work/data" "invalid.recall.window.$$" "$work/models" "$work/pictures" date date 2>&1 | cut -c1-1500
code=$?
pkill -x RecallApp; pkill -x TextEdit
ls "$work/pictures"
for name in date-menu date-question date-kept; do
    [ -f "$work/pictures/$name.png" ] || continue
    sips -Z 640 -s format heic -s formatOptions 35 "$work/pictures/$name.png" --out "$work/$name.heic" > /dev/null 2>&1
    [ "$(stat -f %z "$work/$name.heic")" -lt 14000 ] && echo "PICTURE $name $(base64 -b 0 -i "$work/$name.heic")"
done
finish "$code"
}
