#!/bin/bash
set -u -o pipefail
[ $# = 2 ] || { echo "Usage: Tests/PageMap/map.sh BROWSER EMPTY_FOLDER"; exit 2; }
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
browser=$1 work=$2 app=
here=$(cd "$(dirname "$0")" && pwd)
finish() { [ -d "$work/disk" ] && /usr/bin/hdiutil detach -quiet -force "$work/disk"; echo "TOGETHER FINISHED $1 AT $(date +%s)"; exit "$1"; }
mkdir -p "$work" || finish 20
echo "START $(date +%s) MACOS $(sw_vers -productVersion) TOOLS $(git -C "$here" rev-parse HEAD)"
xcrun swiftc -O -swift-version 5 "$here/map.swift" -o "$work/tool" 2>&1 | grep error: && finish 25
disk() {
    curl -sSfL --max-time 300 -o "$work/b.dmg" "$1" || finish 26
    mkdir "$work/disk" && /usr/bin/hdiutil attach -quiet -nobrowse -readonly -mountpoint "$work/disk" "$work/b.dmg" || finish 26
    cp -R "$work/disk/$2.app" "$work/" || finish 26
}
case $browser in
    safari) ;;
    chrome) app="Google Chrome"; disk "https://dl.google.com/chrome/mac/universal/stable/GGRO/googlechrome.dmg" "$app" ;;
    brave) app="Brave Browser"; disk "https://laptop-updates.brave.com/latest/osx/release" "$app" ;;
    edge)
        app="Microsoft Edge"
        curl -sSfL --max-time 300 -o "$work/b.pkg" "https://go.microsoft.com/fwlink/?linkid=2093504" || finish 26
        /usr/sbin/pkgutil --expand-full "$work/b.pkg" "$work/pkg" || finish 26
        found=$(find "$work/pkg" -maxdepth 5 -name "$app.app" -type d | head -1)
        [ -n "$found" ] && cp -R "$found" "$work/" || finish 26
        ;;
    *) finish 2 ;;
esac
binary=/usr/bin/true
if [ -n "$app" ]; then
    binary="$work/$app.app/Contents/MacOS/$app"
    /usr/bin/codesign --verify --strict "$work/$app.app" && echo "SIGNED" || echo "NOT SIGNED"
    echo "VERSION $("$binary" --version)"
fi
/usr/bin/python3 -B "$here/map.py" "$work" "$browser" "$binary" 2>&1
finish $?
