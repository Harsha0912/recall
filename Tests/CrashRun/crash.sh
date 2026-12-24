#!/bin/bash
set -u -o pipefail
[ $# = 4 ] || { echo "Usage: Tests/CrashRun/crash.sh COMMIT PLAN MINUTES WORK_FOLDER, plans: smoke fresh big permissions quits microphone"; exit 2; }
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
[ "$(sysctl -n kern.hv_vmm_present)" = 1 ] || { echo "Only for virtual Macs."; exit 3; }
commit=$1 plan=$2 minutes=$3 work=$4
here=$(cd "$(dirname "$0")" && pwd)
finish() { echo "HOUR FINISHED $1 AT $(date +%s)"; exit "$1"; }
mkdir -p "$work/models"
echo "START $(date +%s) CPUS $(sysctl -n hw.ncpu) MEM_GB $(($(sysctl -n hw.memsize) / 1073741824)) MACOS $(sw_vers -productVersion) MACHINE $(ioreg -rd1 -c IOPlatformExpertDevice | grep IOPlatformUUID | shasum -a 256 | cut -c1-12)"
git clone -q --no-checkout "$(git -C "$here" rev-parse --show-toplevel)" "$work/app" || finish 20
cd "$work/app" || finish 20
git cat-file -e "$commit^{commit}" 2>/dev/null || git fetch -q https://github.com/Harsha0912/recall.git "$commit" || finish 21
git -c advice.detachedHead=false checkout -q --detach "$commit" || finish 21
echo "APP $(git rev-parse HEAD) TOOLS $(git -C "$here" rev-parse HEAD)"
build() {
    local began
    began=$(date +%s)
    RECALL_SIGN_IDENTITY=- scripts/build-app.sh > "$work/build-$1.log" 2>&1 || { grep error: "$work/build-$1.log" | head; tail -5 "$work/build-$1.log"; finish 23; }
    echo "BUILD $1 SECONDS $(($(date +%s) - began))"
}
for try in 1 2 3 4; do
    swift package resolve > "$work/resolve.log" 2>&1 && break
    echo "DOWNLOAD FAILED, try $try"
    [ "$try" = 4 ] && { grep error: "$work/resolve.log" | head -5; finish 22; }
    sleep 45
done
build plain
for program in RecallApp recall; do
    /usr/bin/python3 -I "$here/frame_scan.py" "build/Recall.app/Contents/MacOS/$program" > "$work/scan-$program.txt" 2>&1
    echo "SCAN $program EXIT $? $(grep -m1 'TOO SMALL' "$work/scan-$program.txt" | sed 's/^.*records/records/')"
    grep -A6 'TOO SMALL [1-9]' "$work/scan-$program.txt" | cut -c1-220
    grep -E 'Error' "$work/scan-$program.txt" | tail -2
done
cp "$here/fill.swift" Sources/RecallCLI/FillCommand.swift
cp "$here/check.swift" Sources/RecallStorage/CrashCheck.swift
cp "$here/writer.swift" Sources/RecallApp/CrashWriter.swift
/usr/bin/python3 -I - <<'P' || finish 27
def once(path, old, new):
    text = open(path).read()
    assert text.count(old) == 1, path
    open(path, "w").write(text.replace(old, new))
line = "    public func readKey(named name: KeyName) throws -> Data? {\n"
once("Sources/RecallKeychain/KeychainKeyStore.swift", line, line + '        if service.hasPrefix("crashtest.") {\n            return Data((0..<32).map { UInt8(truncatingIfNeeded: $0 &+ name.rawValue.count) })\n        }\n')
once("Sources/RecallCLI/DebugCommand.swift", "[SimulateCommand.self, RowsCommand.self]", "[SimulateCommand.self, RowsCommand.self, FillCommand.self, CrashCheckCommand.self, CallSoundCommand.self]")
line = "                self.context = context\n"
once("Sources/RecallApp/AppDelegate.swift", line, line + "                CrashWriter.start(context.database, in: directory)\n")
P
/usr/bin/python3 -I "$here/quit_log.py" || finish 28
build test
app="$work/app/build/Recall.app"
/usr/bin/plutil -replace CFBundleIdentifier -string test.example.recall-crash "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - --identifier test.example.recall-crash --preserve-metadata=entitlements,flags,runtime "$app" 2>&1 | tail -1
/usr/bin/codesign --verify --deep --strict "$app" || finish 24
xcrun swiftc -O -swift-version 5 "$here/work.swift" -o "$work/work" > "$work/compile-work.log" 2>&1 || { grep -m5 error: "$work/compile-work.log"; finish 25; }
xcrun swiftc -O -swift-version 5 "$here/helper.swift" -o "$work/helper" > "$work/compile-helper.log" 2>&1 || { grep -m5 error: "$work/compile-helper.log"; finish 25; }
xcrun swiftc -O -swift-version 5 -parse-as-library "$here/window.swift" -o "$work/window" > "$work/compile-window.log" 2>&1 || { grep -m5 error: "$work/compile-window.log"; echo "WINDOW NOT BUILT"; }
xcrun clang -fobjc-arc -framework Cocoa -Wl,-undefined,dynamic_lookup "$here/display.m" -o "$work/display" > "$work/compile-display.log" 2>&1 || { grep -m5 error: "$work/compile-display.log"; finish 25; }
bundle="$work/Meeting.app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Resources"
cp "$work/work" "$bundle/MacOS/Meeting"
/usr/bin/plutil -create xml1 "$bundle/Info.plist"
for pair in "CFBundleIdentifier test.example.meeting" "CFBundleName Meeting" "CFBundleExecutable Meeting" "CFBundlePackageType APPL"; do
    /usr/bin/plutil -insert "${pair% *}" -string "${pair#* }" "$bundle/Info.plist"
done
/usr/bin/say "We should review the budget on Thursday, and the delivery is late again, so the launch moves. Can you check the numbers before the meeting?" -o "$bundle/Resources/1.aiff"
/usr/bin/python3 -B "$here/crash.py" "$work" "$app" "$commit" "$plan" "$minutes" 2>&1
finish $?
