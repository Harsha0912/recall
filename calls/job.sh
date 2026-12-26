#!/bin/bash
set -u -o pipefail
here=$(cd "$(dirname "$0")" && pwd)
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
    pkill -KILL -f "${p/./\\.}/" || true
    rm -rf "$p"
}
own || { echo STOPPED_NO_FOLDER; exit 20; }
trap clean EXIT
cd "$p" || exit 1
echo "START MACOS $(sw_vers -productVersion) CPUS $(sysctl -n hw.ncpu)"
xcrun swiftc -O -swift-version 5 "$here/holes.swift" -o holes > hands.log 2>&1 || { grep error: hands.log | head; echo STOPPED_HOLES_DO_NOT_COMPILE; exit 25; }
./holes check | grep -E "^(HOLES|HOLE|PLACE)" | sed "s/^/MADE UP: /"
/usr/bin/ditto --noqtn "/Applications/Google Chrome.app" "$p/Google Chrome.app" || { echo STOPPED_NO_COPY_OF_CHROME; exit 26; }
/usr/bin/xattr -cr "$p/Google Chrome.app" || { echo STOPPED_MARKS_NOT_CLEARED; exit 28; }
/usr/bin/xattr -lr "$p/Google Chrome.app" 2> /dev/null | grep -c 'com.apple.quarantine' | sed 's/^/COPY files with the downloaded mark: /'
if /usr/bin/xattr -p com.apple.quarantine "$p/Google Chrome.app" > /dev/null 2>&1; then echo STOPPED_COPY_STILL_MARKED; exit 29; fi
/usr/bin/codesign --verify --strict "$p/Google Chrome.app" && echo "COPY is whole" || { echo STOPPED_COPY_NOT_WHOLE; exit 27; }
perl -e 'alarm 420; exec @ARGV' /usr/bin/python3 -I -B "$here/long_tone.py" "$p" "$p/Google Chrome.app"
result=$?
echo "DONE $(sw_vers -productVersion) $result"
exit "$result"
