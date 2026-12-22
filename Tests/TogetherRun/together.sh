#!/bin/bash
set -u -o pipefail
[ $# = 2 ] || { echo "Usage: Tests/TogetherRun/together.sh COMMIT EMPTY_FOLDER"; exit 2; }
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
commit=$1 work=$2
here=$(cd "$(dirname "$0")" && pwd)
finish() { echo "TOGETHER FINISHED $1 AT $(date +%s)"; exit "$1"; }
mkdir -p "$work" || finish 20
echo "START $(date +%s) CPUS $(sysctl -n hw.ncpu) MEM_GB $(($(sysctl -n hw.memsize) / 1073741824)) MACOS $(sw_vers -productVersion)"
git clone -q --no-checkout "$(git -C "$here" rev-parse --show-toplevel)" "$work/app" || finish 20
cd "$work/app" || finish 20
git cat-file -e "$commit^{commit}" 2>/dev/null || git fetch -q https://github.com/Harsha0912/recall.git "$commit" || finish 21
git -c advice.detachedHead=false checkout -q --detach "$commit" || finish 21
echo "APP $(git rev-parse HEAD) TOOLS $(git -C "$here" rev-parse HEAD)"
began=$(date +%s)
RECALL_SIGN_IDENTITY=- scripts/build-app.sh > "$work/build.log" 2>&1 || { grep error "$work/build.log" | head; tail -5 "$work/build.log"; finish 23; }
echo "BUILD SECONDS $(($(date +%s) - began))"
xcrun swiftc -O -swift-version 5 "$here/tool.swift" -o "$work/tool" 2>&1 | grep error: && finish 25
for name in Notes Vault Diary; do
    bundle="$work/$name.app/Contents"
    mkdir -p "$bundle/MacOS"
    cp "$work/tool" "$bundle/MacOS/$name"
    /usr/bin/plutil -create xml1 "$bundle/Info.plist"
    for pair in "CFBundleIdentifier test.example.$(echo "$name" | tr '[:upper:]' '[:lower:]')" "CFBundleName $name" "CFBundleExecutable $name" "CFBundlePackageType APPL"; do
        /usr/bin/plutil -insert "${pair% *}" -string "${pair#* }" "$bundle/Info.plist"
    done
done
voice() { /usr/bin/say -o "$work/$1.aiff" "$2 $2 $2" || finish 26; }
voice deleted "The canyon lobster report is late again. Please move the canyon lobster meeting to Friday."
voice plain "The velvet giraffe report is ready today. Please send the velvet giraffe notes to everyone."
voice app "The saffron walrus report is private. Please keep the saffron walrus numbers in this room."
voice before "The copper teapot report has two pages. Please print the copper teapot summary this morning."
voice paused "The cello penguin report is missing. Please find the cello penguin folder before lunch."
/usr/bin/afconvert -f WAVE -d LEI16@16000 -c 1 "$work/plain.aiff" "$work/plain.wav"
/usr/bin/python3 -B "$here/run.py" "$work" "$work/app/build/Recall.app" "$commit" 2>&1
finish $?
