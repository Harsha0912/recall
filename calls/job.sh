#!/bin/bash
set -u -o pipefail
kind=$1 first=$2 old=$3 new=$4 here=$(cd "$(dirname "$0")" && pwd)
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
group=turn label="$kind-$(sw_vers -productVersion)" os=$(sw_vers -productVersion)
echo "REPOSITORY ${GITHUB_REPOSITORY:-none} KIND $kind FIRST $first 1.0.4 $old A $new"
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
/usr/bin/python3 -B "$here/run.py" "$p/w" sound "$group" "$label" || { echo STOPPED_SOUND_CHECK_FAILED; exit 9; }
name=test.example.recall-any-call evidence=${ANY_CALL_EVIDENCE:?}
unset ANY_CALL_EVIDENCE
build() {
    local version=$1 commit=$2 s
    s=$(date +%s)
    git init -q "$p/src-$version" && cd "$p/src-$version" || exit 1
    git fetch -q --depth 1 https://github.com/Harsha0912/recall.git "$commit" || git fetch -q --depth 1 "https://github.com/$GITHUB_REPOSITORY.git" "$commit" || { echo STOPPED_NO_SOURCE; exit 21; }
    git -c advice.detachedHead=false checkout -q --detach FETCH_HEAD || exit 21
    [ "$(git rev-parse HEAD)" = "$commit" ] || { echo STOPPED_OTHER_COMMIT; exit 21; }
    RECALL_SIGN_IDENTITY=- scripts/build-app.sh > "$p/build-$version.log" 2>&1 || { grep error "$p/build-$version.log" | head; tail -5 "$p/build-$version.log"; echo STOPPED_NO_BUILD; exit 23; }
    mkdir -p "$p/apps/$version"
    cp -R build/Recall.app "$p/apps/$version/Recall.app"
    /usr/bin/plutil -replace CFBundleIdentifier -string $name "$p/apps/$version/Recall.app/Contents/Info.plist"
    /usr/bin/codesign --force --sign - --identifier $name --preserve-metadata=entitlements,flags,runtime "$p/apps/$version/Recall.app" 2> /dev/null
    /usr/bin/codesign --verify --deep --strict "$p/apps/$version/Recall.app" || { echo STOPPED_BAD_SIGNATURE; exit 24; }
    echo "BUILT $version $commit SECONDS $(($(date +%s) - s)), code unchanged: $(git status --porcelain | wc -l | tr -d ' ') changes"
    cd "$p" && rm -rf "$p/src-$version"
}
build 104 "$old"
build A "$new"
/usr/bin/afconvert -f WAVE -d LEI16@16000 -c 1 "$p/w/voices/main-00.wav" "$p/voice.wav"
echo "MODEL $(RECALL_DATA_DIR="$p/d" RECALL_MODELS_DIR="$p/w/models" RECALL_KEYCHAIN_SERVICE=$name.model perl -e 'alarm 900; exec @ARGV' "$p/apps/104/Recall.app/Contents/MacOS/recall" transcribe "$p/voice.wav" 2>&1 | tail -2 | cut -c1-200 | tr '\n' ' ')"
result=0
turn() {
    local n=$1 version=$2 group=$3 private=$4 folder="$p/turn-$1"
    /bin/cp -cR "$p/w" "$folder" && cp -R "$p/apps/$version/Recall.app" "$folder/app/Recall.app" || { echo STOPPED_NO_COPY; result=8; return; }
    /usr/bin/defaults delete $name > /dev/null 2>&1
    echo "TURN $n VERSION $version GROUP $group PRIVATE $private"
    ANY_CALL_PRIVATE=$private ANY_CALL_ASKS=meet ANY_CALL_EVIDENCE="$evidence/turn-$n-$version-$group" /usr/bin/python3 -B "$here/run.py" "$folder" run "$group" "$n-$version-$os" || { echo "TURN_FAILED $n $version"; result=8; }
    [ ! -f "$folder/test.keychain-db" ] || /usr/bin/security delete-keychain "$folder/test.keychain-db"
    pkill -f "${folder/./\\.}/" || true
    rm -rf "$folder"
    sleep 5
}
[ "$first" = A ] && second=104 || second=A
mkdir -p "$evidence"
if [ "$kind" = stops ]; then
    turn 1 "$first" turn 1
    turn 2 "$second" turn 1
    turn 3 "$second" turn 1
    turn 4 "$first" turn 1
else
    turn 1 "$first" no-yes 1
    turn 2 "$second" no-yes 1
    turn 3 "$second" left-out 0
    turn 4 "$first" left-out 0
fi
echo "DONE $label"
exit "$result"
