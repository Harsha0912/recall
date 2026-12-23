#!/bin/bash
set -u -o pipefail
[ $# = 4 ] || { echo "Usage: Tests/LongRun/long.sh COMMIT default|served|steady|rounds|calls|notes HOURS WORK_FOLDER"; exit 2; }
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
commit=$1 arm=$2 hours=$3 work=$4
here=$(cd "$(dirname "$0")" && pwd)
finish() { echo "LONG FINISHED $1 AT $(date +%s)"; exit "$1"; }
case "$arm" in default | served | steady | rounds | calls | notes) ;; *) finish 2 ;; esac
mkdir -p "$work/models"
for key in NSAutomaticCapitalizationEnabled NSAutomaticSpellingCorrectionEnabled NSAutomaticPeriodSubstitutionEnabled NSAutomaticTextCompletionEnabled NSAutomaticInlinePredictionEnabled; do
    /usr/bin/defaults write -g "$key" -bool false
done
echo "START $(date +%s) CPUS $(sysctl -n hw.ncpu) MEM_GB $(($(sysctl -n hw.memsize) / 1073741824)) FREE_GB $(df -g "$work" | awk 'NR==2{print $4}') MACOS $(sw_vers -productVersion)"
git clone -q --no-checkout "$(git -C "$here" rev-parse --show-toplevel)" "$work/app" && cd "$work/app" || finish 20
git cat-file -e "$commit^{commit}" 2>/dev/null || git fetch -q https://github.com/Harsha0912/recall.git "$commit" || finish 21
git -c advice.detachedHead=false checkout -q --detach "$commit" || finish 21
echo "APP $(git rev-parse HEAD) TOOLS $(git -C "$here" rev-parse HEAD) ARM $arm HOURS $hours"
if [ "$arm" = notes ]; then
    /usr/bin/python3 -I - Sources/RecallApp/MeetingSignalHardware.swift <<'PATCH' || finish 28
import sys
text = open(sys.argv[1]).read()
real = "guard let input = number(object, kAudioProcessPropertyIsRunningInput),"
assert text.count(real) == 1
made = 'guard let input = number(object, kAudioProcessPropertyIsRunningInput).map({ Self.bundle(object) == "com.microsoft.teams2" ? UInt32(1) : $0 }),'
open(sys.argv[1], "w").write(text.replace(real, made))
PATCH
    git diff
    echo "MADE UP: this test build is told that the call app uses the microphone, and that the Mac was locked once. All else is Recall's own code."
fi
if [ "$arm" = steady ] || [ "$arm" = rounds ]; then
    /usr/bin/python3 -I - Sources/RecallKeychain/KeychainKeyStore.swift <<'PATCH' || finish 28
import sys
text = open(sys.argv[1]).read()
line = "    public func readKey(named name: KeyName) throws -> Data? {\n"
assert text.count(line) == 1
made = """        if service.hasPrefix("longtest.") {
            return Data((0..<32).map { UInt8(truncatingIfNeeded: $0 &+ name.rawValue.count) })
        }
"""
open(sys.argv[1], "w").write(text.replace(line, line + made))
PATCH
    git diff
    echo "MADE UP: this test build uses a fixed key instead of the Keychain, so the big made-up history can be filled. All else is Recall's own code."
fi
began=$(date +%s)
RECALL_SIGN_IDENTITY=- scripts/build-app.sh > "$work/build.log" 2>&1 || { grep error "$work/build.log" | head; tail -5 "$work/build.log"; finish 23; }
cp -R build/Recall.app "$work/Recall.app" || finish 23
app="$work/Recall.app"
/usr/bin/plutil -replace CFBundleIdentifier -string test.example.recall-long "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - --identifier test.example.recall-long --preserve-metadata=entitlements,flags,runtime "$app" 2>&1 | tail -1
/usr/bin/codesign --verify --deep --strict "$app" || finish 24
echo "BUILD SECONDS $(($(date +%s) - began))"
if [ "$arm" = steady ] || [ "$arm" = rounds ]; then
    mkdir -p Tests/LongSeed && cp "$here/seed.swift" Tests/LongSeed/main.swift
    /usr/bin/python3 -I - Package.swift <<'PATCH' || finish 26
import sys
text = open(sys.argv[1]).read()
at = text.index("        .testTarget(")
target = '        .executableTarget(name: "LongSeed", dependencies: ["RecallCore", "RecallStorage", "RecallKeychain"], path: "Tests/LongSeed"),\n\n'
open(sys.argv[1], "w").write(text[:at] + target + text[at:])
PATCH
    swift build --disable-keychain -c release --product LongSeed > "$work/seed.log" 2>&1 || { grep error: "$work/seed.log" | head; tail -3 "$work/seed.log"; finish 26; }
    bin=$(swift build --disable-keychain -c release --show-bin-path)
    printf '#!/bin/bash\nexec "%s/LongSeed" "$@"\n' "$bin" > "$work/seed" && chmod +x "$work/seed" || finish 26
    said=$("$work/seed" 2>&1)
    case "$said" in *"Only for cloud Macs"*) ;; *) echo "THE HISTORY FILLER DOES NOT START"; echo "${said:0:600}"; finish 26 ;; esac
    if [ "$arm" = rounds ]; then
        mkdir -m 700 "$work/try"
        said=$(RECALL_DATA_DIR="$work/try" RECALL_KEYCHAIN_SERVICE=longtest.try /usr/bin/perl -e 'alarm 120; exec @ARGV' "$work/seed" "$work/try" 2 clips 2>&1)
        echo "CLIP TRY ${said:0:400}"
        case "$said" in *"CLIPS added 2, microphone clips waiting 2"*) ;; *) finish 29 ;; esac
    fi
fi
xcrun swiftc -O -swift-version 5 "$here/hands.swift" -o "$work/hands" 2>&1 | grep error: && finish 25
bundle="$work/Call.app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Resources"
cp "$work/hands" "$bundle/MacOS/Call"
/usr/bin/plutil -create xml1 "$bundle/Info.plist"
for pair in "CFBundleIdentifier test.example.longcall" "CFBundleName Call" "CFBundleExecutable Call" "CFBundlePackageType APPL"; do
    /usr/bin/plutil -insert "${pair% *}" -string "${pair#* }" "$bundle/Info.plist"
done
/usr/bin/python3 -B "$here/long.py" voices "$work" || finish 27
n=0
for text in "$work"/voices/*.txt; do
    n=$((n + 1))
    voice=$(echo Samantha Daniel Karen | cut -d' ' -f$((n % 3 + 1)))
    out="$bundle/Resources/$(basename "$text" .txt).aiff"
    /usr/bin/say -v "$voice" -f "$text" -o "$out" 2>/dev/null || /usr/bin/say -f "$text" -o "$out"
done
echo "VOICES $(ls "$bundle/Resources" | wc -l | tr -d ' ') BYTES $(cat "$bundle"/Resources/*.aiff | wc -c | tr -d ' ')"
/usr/bin/python3 -B "$here/long.py" run "$work" "$app" "$arm" "$hours" 2>&1
finish $?
