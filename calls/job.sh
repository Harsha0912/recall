#!/bin/bash
set -u -o pipefail
label=$1 commit=$2 here=$(cd "$(dirname "$0")" && pwd)
[ "$(uname -sm)" = 'Darwin arm64' ] || { echo NOT_A_MAC; exit 19; }
[ "${RECALL_CLOUD_JOB:-}" = 1 ] && [ "${GITHUB_ACTIONS:-}" = true ] && [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] && [ "$(id -un)" = runner ] || { echo ONLY_FOR_GITHUBS_OWN_MACS; exit 3; }
p=$(mktemp -d /private/tmp/recalljob.XXXXXXXX) || { echo STOPPED_NO_FOLDER; exit 20; }
readonly p
own() {
    local shape='^/private/tmp/recalljob\.[A-Za-z0-9]{8}$'
    [[ "$p" =~ $shape ]] && [ -d "$p" ] && [ ! -L "$p" ] && [ -O "$p" ]
}
clean() {
    cd /
    own || { echo CLEANED_NOTHING_NOT_OUR_FOLDER; return 0; }
    pkill -f "${p/./\\.}/" || true
    rm -rf "$p"
}
own || { echo STOPPED_NO_FOLDER; exit 20; }
trap clean EXIT
cd "$p" || exit 1
echo "REPOSITORY ${GITHUB_REPOSITORY:-none} COMMIT $commit"
echo "START MACOS $(sw_vers -productVersion) CPUS $(sysctl -n hw.ncpu) MEM_GB $(($(sysctl -n hw.memsize) / 1073741824))"
mkdir -p w/models w/app
xcrun swiftc -O -swift-version 5 "$here/stand.swift" -o w/stand 2>&1 | grep error: && exit 25
/usr/bin/python3 -B "$here/calls.py" "$p/w" "$label" check || { echo STOPPED_THIS_MAC_IS_NOT_READY; exit 7; }
[ "$label" = check ] && { echo READY; exit 0; }
git init -q src && cd src || exit 1
git fetch -q --depth 1 "https://github.com/${GITHUB_REPOSITORY:-Harsha0912/recall}.git" "$commit" 2> /dev/null || git fetch -q --depth 1 https://github.com/Harsha0912/recall.git "$commit" || { echo STOPPED_NO_SOURCE; exit 21; }
git -c advice.detachedHead=false checkout -q --detach FETCH_HEAD || exit 21
[ "$(git rev-parse HEAD)" = "$commit" ] || { echo STOPPED_OTHER_COMMIT; exit 21; }
/usr/bin/python3 -I - <<'PATCH' || { echo STOPPED_NO_PATCH; exit 26; }
path = "Sources/RecallApp/AppDelegate+Meetings.swift"
text = open(path).read()
at = "            micAvailable: { [weak self] in\n"
assert text.count(at) == 1
open(path, "w").write(text.replace(at, at + '                if ProcessInfo.processInfo.environment["RECALL_CLOUD_JOB"] != nil { return true }\n'))
PATCH
echo "TEST-ONLY WORKING MICROPHONE $(git diff --numstat | tr '\t' ' ')"
s=$(date +%s)
RECALL_SIGN_IDENTITY=- scripts/build-app.sh > "$p/build.log" 2>&1 || { grep error "$p/build.log" | head; tail -5 "$p/build.log"; echo STOPPED_NO_BUILD; exit 23; }
name=test.example.recall-quitting-calls app="$p/w/app/Recall.app"
cp -R build/Recall.app "$app"
/usr/bin/plutil -replace CFBundleIdentifier -string $name "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - --identifier $name --preserve-metadata=entitlements,flags,runtime "$app" 2>/dev/null
/usr/bin/codesign --verify --deep --strict "$app" || { echo STOPPED_BAD_SIGNATURE; exit 24; }
echo "BUILT $label $commit SECONDS $(($(date +%s) - s))"
/usr/bin/afconvert -f WAVE -d LEI16@16000 -c 1 "$p/w/voices/v0.aiff" "$p/voice.wav"
echo "MODEL $(RECALL_DATA_DIR="$p/d" RECALL_MODELS_DIR="$p/w/models" RECALL_KEYCHAIN_SERVICE=$name.model perl -e 'alarm 900; exec @ARGV' "$app/Contents/MacOS/recall" transcribe "$p/voice.wav" 2>&1 | tail -2 | cut -c1-200 | tr '\n' ' ')"
/usr/bin/python3 -B "$here/calls.py" "$p/w" "$label" run
echo "DONE $label"
