#!/bin/bash
set -u -o pipefail
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
[ "$(sysctl -n kern.hv_vmm_present)" = 1 ] || { echo "Only for virtual Macs."; exit 3; }
part=$1 commit=$2 work=$3
here=$(cd "$(dirname "$0")" && pwd)
if [ "$part" = run ]; then
    [ "$(cat "$work/commit.txt")" = "$commit" ] || { echo "The build is from another commit"; exit 26; }
    /usr/bin/codesign --verify --deep --strict "$work/Recall.app" || exit 24
    echo "APP $commit TOOLS $(git -C "$here" rev-parse HEAD)"
    echo "MACOS $(sw_vers -productVersion) CPUS $(sysctl -n hw.ncpu) MEM_GB $(($(sysctl -n hw.memsize) / 1073741824))"
    exec /usr/bin/python3 -u -B "$here/walk.py" "$work" "$commit" "${@:4}" 2>&1
fi
mkdir -p "$work"
git clone -q --no-checkout "$(git -C "$here" rev-parse --show-toplevel)" "$work/source" || exit 20
cd "$work/source" || exit 20
git cat-file -e "$commit^{commit}" 2>/dev/null || git fetch -q "https://github.com/$GITHUB_REPOSITORY.git" "$commit" || exit 21
git -c advice.detachedHead=false checkout -q --detach "$commit" || exit 21
for try in 1 2 3 4; do
    swift package resolve > "$work/resolve.log" 2>&1 && break
    [ "$try" = 4 ] && { grep error: "$work/resolve.log" | head -5; exit 22; }
    sleep 45
done
cp "$here/commands.swift" Sources/RecallCLI/WalkCommands.swift
/usr/bin/python3 -I - <<'P' || exit 27
def once(path, old, new):
    text = open(path).read()
    assert text.count(old) == 1, path
    open(path, "w").write(text.replace(old, new))
line = "    public func readKey(named name: KeyName) throws -> Data? {\n"
once("Sources/RecallKeychain/KeychainKeyStore.swift", line, line + '        if service.hasPrefix("walktest.") {\n            return Data((0..<32).map { UInt8(truncatingIfNeeded: $0 &+ name.rawValue.count) })\n        }\n')
once("Sources/RecallCLI/DebugCommand.swift", "[SimulateCommand.self, RowsCommand.self]", "[SimulateCommand.self, RowsCommand.self, FillCommand.self, SoundCommand.self]")
line = "            micAvailable: { [weak self] in\n"
once("Sources/RecallApp/AppDelegate+Meetings.swift", line, line + '                if ProcessInfo.processInfo.environment["RECALL_CLOUD_JOB"] == "1" { return true }\n')
P
began=$(date +%s)
RECALL_SIGN_IDENTITY=- scripts/build-app.sh > "$work/build.log" 2>&1 || { grep error: "$work/build.log" | head; tail -5 "$work/build.log"; exit 23; }
echo "BUILD SECONDS $(($(date +%s) - began))"
ditto build/Recall.app "$work/pack/Recall.app"
/usr/bin/plutil -replace CFBundleIdentifier -string test.example.recall-walk "$work/pack/Recall.app/Contents/Info.plist"
/usr/bin/codesign --force --sign - --identifier test.example.recall-walk --preserve-metadata=entitlements,flags,runtime "$work/pack/Recall.app" 2>&1 | tail -1
/usr/bin/codesign --verify --deep --strict "$work/pack/Recall.app" || exit 24
echo "$commit" > "$work/pack/commit.txt"
ditto -c -k "$work/pack" "$work/Recall-test-only.zip" || exit 29
echo "BUILD FINISHED"
