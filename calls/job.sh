#!/bin/bash
set -u -o pipefail
group=$1 commit=$2 here=$(cd "$(dirname "$0")" && pwd)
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
label="$group-$(sw_vers -productVersion)"
echo "REPOSITORY ${GITHUB_REPOSITORY:-none} COMMIT $commit GROUP $group"
echo "START MACOS $(sw_vers -productVersion) CPUS $(sysctl -n hw.ncpu) MEM_GB $(($(sysctl -n hw.memsize) / 1073741824))"
mkdir -p w/models w/app
xcrun swiftc -O -swift-version 5 "$here/hands.swift" -o w/hands > hands.log 2>&1 || { grep error: hands.log | head; echo STOPPED_HANDS_DO_NOT_COMPILE; exit 25; }
/usr/bin/ditto --noqtn "/Applications/Google Chrome.app" "$p/Google Chrome.app" || { echo STOPPED_NO_COPY_OF_CHROME; exit 26; }
/usr/bin/xattr -cr "$p/Google Chrome.app" || { echo STOPPED_MARKS_NOT_CLEARED; exit 28; }
if /usr/bin/xattr -p com.apple.quarantine "$p/Google Chrome.app" > /dev/null 2>&1; then echo STOPPED_COPY_STILL_MARKED; exit 29; fi
/usr/bin/codesign --verify --strict "$p/Google Chrome.app" && echo "COPY is whole" || { echo STOPPED_COPY_NOT_WHOLE; exit 27; }
driver=BlackHole2ch-0.7.1.pkg sum=57b540f27a3e29c37e310e01bee0fdfab76733087e47f997ef9dccf851400dcf
if curl -fsS -m 120 -o "$driver" "https://existential.audio/downloads/$driver" && echo "$sum  $driver" | shasum -a 256 -c --quiet; then
    sudo -n installer -pkg "$driver" -target / > driver.log 2>&1 && { sudo -n launchctl kickstart -k system/com.apple.audio.coreaudiod || sudo -n killall coreaudiod; } >> driver.log 2>&1
    echo "DRIVER ended with $?"
    sleep 8
else
    echo "DRIVER not fetched"
fi
xcrun swiftc -O -swift-version 5 "$here/look.swift" -o w/look || { echo STOPPED_LOOK_DOES_NOT_COMPILE; exit 25; }
/usr/bin/python3 -B "$here/run.py" "$p/w" check "$group" "$label" || { echo STOPPED_CHECK_FAILED; exit 7; }
/usr/bin/python3 -I -B "$here/chrome-microphone.py" || { echo STOPPED_NO_MICROPHONE_FOR_CHROME; exit 30; }
/usr/bin/python3 -B "$here/run.py" "$p/w" sound "$group" "$label" || { echo STOPPED_SOUND_CHECK_FAILED; exit 9; }
name=test.example.recall-any-call app="$p/w/app/Recall.app"
curl -fsSL -m 300 -o recall.zip https://github.com/Harsha0912/recall/releases/download/v1.0.3/Recall-1.0.3.zip || { echo STOPPED_NOT_FETCHED; exit 21; }
echo "1e6f92c419b4b00eefa6c1e7b6a35a23d76cb4a617de90c328fbb0d904410618  recall.zip" | shasum -a 256 -c --quiet || { echo STOPPED_OTHER_FILE; exit 22; }
/usr/bin/ditto -x -k recall.zip "$p/w/published" && [ -d "$p/w/published/Recall.app" ] || { echo STOPPED_NOT_UNPACKED; exit 23; }
/usr/bin/codesign --verify --deep --strict "$p/w/published/Recall.app" || { echo STOPPED_BAD_SIGNATURE; exit 24; }
if [[ "$group" = published* ]]; then
    /usr/bin/ditto "$p/w/published/Recall.app" "$app" && /usr/bin/codesign --verify --deep --strict "$app" || { echo STOPPED_BAD_SIGNATURE; exit 24; }
    export ANY_CALL_ID=io.github.harsha0912.recall ANY_CALL_ASKS=meet
    echo "PUBLISHED Recall $(/usr/bin/plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist"), its own notes for Google Meet"
else
    git init -q src && cd src || exit 1
    git fetch -q --depth 1 https://github.com/Harsha0912/recall.git "$commit" || git fetch -q --depth 1 "https://github.com/$GITHUB_REPOSITORY.git" "$commit" || { echo STOPPED_NO_SOURCE; exit 21; }
    git -c advice.detachedHead=false checkout -q --detach FETCH_HEAD || exit 21
    [ "$(git rev-parse HEAD)" = "$commit" ] || { echo STOPPED_OTHER_COMMIT; exit 21; }
    s=$(date +%s)
    RECALL_SIGN_IDENTITY=- scripts/build-app.sh > "$p/build.log" 2>&1 || { grep error "$p/build.log" | head; tail -5 "$p/build.log"; echo STOPPED_NO_BUILD; exit 23; }
    cp -R build/Recall.app "$app"
    /usr/bin/plutil -replace CFBundleIdentifier -string $name "$app/Contents/Info.plist"
    /usr/bin/codesign --force --sign - --identifier $name --preserve-metadata=entitlements,flags,runtime "$app" 2> /dev/null
    /usr/bin/codesign --verify --deep --strict "$app" || { echo STOPPED_BAD_SIGNATURE; exit 24; }
    echo "BUILT $label $commit SECONDS $(($(date +%s) - s)), code unchanged: $(git status --porcelain | wc -l | tr -d ' ') changes"
fi
/usr/bin/afconvert -f WAVE -d LEI16@16000 -c 1 "$p/w/voices/main-00.wav" "$p/voice.wav"
echo "MODEL $(RECALL_DATA_DIR="$p/d" RECALL_MODELS_DIR="$p/w/models" RECALL_KEYCHAIN_SERVICE=$name.model perl -e 'alarm 900; exec @ARGV' "$app/Contents/MacOS/recall" transcribe "$p/voice.wav" 2>&1 | tail -2 | cut -c1-200 | tr '\n' ' ')"
result=0
/usr/bin/python3 -B "$here/run.py" "$p/w" run "$group" "$label" || { echo STOPPED_RUN_FAILED; result=8; }
if [ "$group" = apps ] || [ "$group" = new ]; then
    perl -e 'alarm 240; exec @ARGV' /usr/bin/python3 -I -B "$here/webkit-owner.py" "$p/w/hands"
    echo "SAFARI CHECK ended with $? (0 passed, 1 failed, 3 no sound played, others: the check itself broke)"
fi
echo "DONE $label"
exit "$result"
