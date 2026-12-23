#!/bin/bash
{
set -u -o pipefail
[ $# = 5 ] || { echo "Usage: Tests/LoseRun/lose.sh COMMIT OLDER_COMMIT PLAN ARM WORK_FOLDER, plans: smoke a b c d, arms: default owner"; exit 2; }
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
commit=$1 older=$2 plan=$3 arm=$4 work=$5
here=$(cd "$(dirname "$0")" && pwd)
repo=$(git -C "$here" rev-parse --show-toplevel)
finish() { echo "LOSE FINISHED $1 AT $(date +%s)"; exit "$1"; }
mkdir -p "$work/models" "$work/keys"
export RECALL_LOSE_KEYS="$work/keys"
keys=Sources/RecallKeychain/KeychainCalls.swift
swap() {
    [ "$(git hash-object $keys)" = "$(git -C "$repo" rev-parse HEAD:$keys)" ] || { echo "KEY CODE CHANGED"; finish 22; }
    cp "$here/FileKeys.swift.txt" $keys || finish 22
    echo "KEYS IN A FILE, not in the Keychain"
}
echo "START $(date +%s) CPUS $(sysctl -n hw.ncpu) MEM_GB $(($(sysctl -n hw.memsize) / 1073741824)) MACOS $(sw_vers -productVersion) MACHINE $(ioreg -rd1 -c IOPlatformExpertDevice | grep IOPlatformUUID | shasum -a 256 | cut -c1-12) FREE_GB $(df -g / | tail -1 | awk '{print $4}')"
id=test.example.recall-lose
make() {
    git -c advice.detachedHead=false checkout -q --force --detach "$1" || finish 21
    swap
    RECALL_SIGN_IDENTITY=- scripts/build-app.sh > "$work/build.log" 2>&1 || { grep error "$work/build.log" | head; tail -5 "$work/build.log"; finish 23; }
    /usr/bin/plutil -replace CFBundleIdentifier -string $id build/Recall.app/Contents/Info.plist
    /usr/bin/codesign --force --sign - --identifier $id --preserve-metadata=entitlements,flags,runtime build/Recall.app 2>&1 | tail -1
    /usr/bin/codesign --verify --deep --strict build/Recall.app || finish 24
    echo "BUILT $(git rev-parse HEAD)"
}
git clone -q --no-checkout "$repo" "$work/app" || finish 20
cd "$work/app" || finish 20
for one in "$commit" "$older"; do
    git cat-file -e "$one^{commit}" 2>/dev/null || git fetch -q https://github.com/Harsha0912/recall.git "$one" || finish 21
done
if [ "$plan" = c ]; then
    make "$older"
    mkdir -p "$work/before" && cp -R build/Recall.app "$work/before/Recall.app" || finish 23
fi
make "$commit"
cd "$repo" || finish 20
echo "TOOLS $(git rev-parse HEAD)"
swap
swift build --disable-keychain -c release -Xswiftc -enable-testing --product LoseCheck > "$work/tools.log" 2>&1 || { grep error: "$work/tools.log" | head; finish 25; }
bin=$(swift build -c release --show-bin-path)
printf '#!/bin/bash\nexec "%s/LoseCheck" "$@"\n' "$bin" > "$work/LoseCheck"
chmod +x "$work/LoseCheck"
xcrun swiftc -O -swift-version 5 "$here/../HourRun/hour.swift" -o "$work/hour" 2>&1 | grep error: && finish 25
bundle="$work/Meeting.app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Resources"
cp "$work/hour" "$bundle/MacOS/Meeting"
/usr/bin/plutil -create xml1 "$bundle/Info.plist"
for pair in "CFBundleIdentifier test.example.meeting" "CFBundleName Meeting" "CFBundleExecutable Meeting" "CFBundlePackageType APPL"; do
    /usr/bin/plutil -insert "${pair% *}" -string "${pair#* }" "$bundle/Info.plist"
done
n=0
for voice in Samantha Daniel Karen; do
    n=$((n + 1))
    echo "We should review the budget on Thursday. I sent the contract back this morning. The delivery is late again, so the launch moves. Can you check the numbers before the meeting? Our designer finished the new search page. Take number $n." > "$work/voice.txt"
    /usr/bin/say -v "$voice" -f "$work/voice.txt" -o "$bundle/Resources/$n.aiff" || /usr/bin/say -f "$work/voice.txt" -o "$bundle/Resources/$n.aiff"
done
/usr/bin/python3 -B "$here/run.py" "$work" "$plan" "$arm" 2>&1
finish $?
}
