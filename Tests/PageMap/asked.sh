#!/bin/bash
set -u -o pipefail
[ $# = 4 ] || { echo "Usage: Tests/PageMap/asked.sh BROWSER-same|BROWSER-same0|BROWSER-silent|BROWSER-each|BROWSER-long|BROWSER-long0|BROWSER-cost BEFORE AFTER EMPTY_FOLDER"; exit 2; }
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
browser=${1%-*} kind=${1#*-} before=$2 after=$3 work=$4 binary=
here=$(cd "$(dirname "$0")" && pwd)
[ "$kind" = same0 ] && exec "$here/kept.sh" "$browser" "$before" "$work" same
[ "$kind" = silent ] && exec "$here/kept.sh" "$browser" "$after" "$work" silent
[ "$kind" = long ] && exec "$here/kept.sh" "$browser" "$after" "$work" long
[ "$kind" = long0 ] && exec "$here/kept.sh" "$browser" "$before" "$work" long
[ "$kind" = each ] && exec "$here/kept.sh" "$browser" "$after" "$work"
[ "$kind" = same ] && exec "$here/kept.sh" "$browser" "$after" "$work" same
finish() { echo "TOGETHER FINISHED $1 AT $(date +%s)"; exit "$1"; }
mkdir -p "$work/apps" || finish 20
echo "START $(date +%s) MACOS $(sw_vers -productVersion) TOOLS $(git -C "$here" rev-parse HEAD)"
. "$here/browsers.sh"
fetch "$browser" || finish 26
xcrun swiftc -O -swift-version 5 "$here/map.swift" -o "$work/tool" 2>&1 | grep error: && finish 25
git clone -q --no-checkout "$(git -C "$here" rev-parse --show-toplevel)" "$work/app" && cd "$work/app" || finish 20
for commit in "$before" "$after"; do
    git cat-file -e "$commit^{commit}" 2>/dev/null || git fetch -q https://github.com/Harsha0912/recall.git "$commit" || finish 21
    git -c advice.detachedHead=false checkout -q --detach "$commit" || finish 21
    RECALL_SIGN_IDENTITY=- scripts/build-app.sh > "$work/build.log" 2>&1 || { grep error "$work/build.log" | head; finish 23; }
    cp -R build/Recall.app "$work/apps/$commit.app" || finish 23
    echo "BUILT $(git rev-parse HEAD) $(date +%s)"
done
/usr/bin/python3 -B "$here/cost.py" "$work" "$browser" "$binary" "$before" "$after" "$after" "$before" 2>&1
finish $?
