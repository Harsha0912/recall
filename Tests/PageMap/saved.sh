#!/bin/bash
set -u -o pipefail
[ $# = 2 ] || { echo "Usage: Tests/PageMap/saved.sh COMMIT EMPTY_FOLDER"; exit 2; }
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
commit=$1 work=$2
here=$(cd "$(dirname "$0")" && pwd)
finish() { echo "TOGETHER FINISHED $1 AT $(date +%s)"; exit "$1"; }
mkdir -p "$work/apps" || finish 20
echo "START $(date +%s) MACOS $(sw_vers -productVersion)"
fetch() {
    local at="$work/get-$1"
    mkdir "$at" && curl -sSfL --max-time 400 -o "$at/file" "$3" || { echo "NOT FETCHED $1"; return; }
    if [ "$1" = edge ]; then
        /usr/sbin/pkgutil --expand-full "$at/file" "$at/out" && cp -R "$(find "$at/out" -maxdepth 5 -name "$2.app" -type d | head -1)" "$work/apps/"
    else
        mkdir "$at/disk" && yes | /usr/bin/hdiutil attach -quiet -nobrowse -readonly -mountpoint "$at/disk" "$at/file" > /dev/null
        cp -R "$at/disk/$2.app" "$work/apps/"
        /usr/bin/hdiutil detach -quiet -force "$at/disk"
    fi
    /usr/bin/codesign --verify --strict "$work/apps/$2.app" && echo "SIGNED $1 $(/usr/bin/plutil -extract CFBundleShortVersionString raw "$work/apps/$2.app/Contents/Info.plist") $(/usr/bin/plutil -extract CFBundleIdentifier raw "$work/apps/$2.app/Contents/Info.plist")"
}
{
    fetch chrome "Google Chrome" "https://dl.google.com/chrome/mac/universal/stable/GGRO/googlechrome.dmg"
    fetch edge "Microsoft Edge" "https://go.microsoft.com/fwlink/?linkid=2093504"
    fetch brave "Brave Browser" "https://laptop-updates.brave.com/latest/osx/release"
    fetch vivaldi "Vivaldi" "https://downloads.vivaldi.com/stable/Vivaldi.8.3.4191.64.universal.dmg"
    fetch opera "Opera" "https://get.geo.opera.com/pub/opera/desktop/142.0.6098.63/mac/Opera_142.0.6098.63_Setup.dmg"
} > "$work/fetch.log" 2>&1 &
git clone -q --no-checkout "$(git -C "$here" rev-parse --show-toplevel)" "$work/app" && cd "$work/app" || finish 20
git cat-file -e "$commit^{commit}" 2>/dev/null || git fetch -q https://github.com/Harsha0912/recall.git "$commit" || finish 21
git -c advice.detachedHead=false checkout -q --detach "$commit" || finish 21
echo "APP $(git rev-parse HEAD) TOOLS $(git -C "$here" rev-parse HEAD)"
RECALL_SIGN_IDENTITY=- scripts/build-app.sh > "$work/build.log" 2>&1 || { grep error "$work/build.log" | head; finish 23; }
xcrun swiftc -O -swift-version 5 "$here/map.swift" -o "$work/tool" 2>&1 | grep error: && finish 25
wait
cat "$work/fetch.log"
/usr/bin/python3 -B "$here/saved.py" "$work" "$work/app/build/Recall.app" 2>&1
finish $?
