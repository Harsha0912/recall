#!/bin/bash
set -u -o pipefail
version=$1 commit=$2 here=$(cd "$(dirname "$0")" && pwd)
[ "${RECALL_CLOUD_JOB:-}" = 1 ] && [ "${GITHUB_ACTIONS:-}" = true ] && [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] && [ "$(id -un)" = runner ] || { echo ONLY_FOR_GITHUBS_OWN_MACS; exit 3; }
w=$(mktemp -d /private/tmp/recalljob.XXXXXXXX) && cd "$w" || exit 20
echo "START MACOS $(sw_vers -productVersion) VERSION $version $(csrutil status)"
xcrun swiftc -O -swift-version 5 "$here/hands.swift" -o hands > hands.log 2>&1 || { grep error: hands.log | head; echo STOPPED_HANDS; exit 25; }
app="$w/app/Recall.app" id=test.example.recall-any-call
mkdir app
if [ "$version" = published ]; then
    curl -fsSL -m 300 -o recall.zip https://github.com/Harsha0912/recall/releases/download/v1.0.3/Recall-1.0.3.zip || { echo STOPPED_NOT_FETCHED; exit 21; }
    echo "1e6f92c419b4b00eefa6c1e7b6a35a23d76cb4a617de90c328fbb0d904410618  recall.zip" | shasum -a 256 -c --quiet || { echo STOPPED_OTHER_FILE; exit 22; }
    /usr/bin/ditto -x -k recall.zip app
    /usr/bin/codesign --force --deep --sign - "$app" 2> /dev/null
    /usr/bin/codesign --force --sign - --identifier io.github.harsha0912.recall "$app/Contents/MacOS/recall" 2> /dev/null
    /usr/bin/plutil -replace CFBundleIdentifier -string $id "$app/Contents/Info.plist"
    /usr/bin/codesign --force --sign - --identifier $id "$app" 2> /dev/null
else
    git init -q src && cd src || exit 1
    git fetch -q --depth 1 https://github.com/Harsha0912/recall.git "$commit" || git fetch -q --depth 1 "https://github.com/$GITHUB_REPOSITORY.git" "$commit" || { echo STOPPED_NO_SOURCE; exit 21; }
    git -c advice.detachedHead=false checkout -q --detach FETCH_HEAD
    [ "$(git rev-parse HEAD)" = "$commit" ] || { echo STOPPED_OTHER_COMMIT; exit 21; }
    RECALL_SIGN_IDENTITY=- scripts/build-app.sh > "$w/build.log" 2>&1 || { grep error "$w/build.log" | head; echo STOPPED_NO_BUILD; exit 23; }
    cp -R build/Recall.app "$app"
    cd "$w" || exit 1
    /usr/bin/plutil -replace CFBundleIdentifier -string $id "$app/Contents/Info.plist"
    /usr/bin/codesign --force --sign - --identifier $id --preserve-metadata=entitlements,flags,runtime "$app" 2> /dev/null
fi
/usr/bin/codesign --verify --deep --strict "$app" || { echo STOPPED_BAD_SIGNATURE; exit 24; }
exec /usr/bin/python3 -I -B "$here/key.py" "$w"
