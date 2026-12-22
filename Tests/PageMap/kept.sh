#!/bin/bash
set -u -o pipefail
[ $# = 3 ] || [ $# = 4 ] || { echo "Usage: Tests/PageMap/kept.sh BROWSER COMMIT EMPTY_FOLDER [same|silent|long]"; exit 2; }
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
browser=$1 commit=$2 work=$3 binary=
here=$(cd "$(dirname "$0")" && pwd)
finish() { echo "TOGETHER FINISHED $1 AT $(date +%s)"; exit "$1"; }
mkdir -p "$work" || finish 20
echo "START $(date +%s) MACOS $(sw_vers -productVersion)"
. "$here/browsers.sh"
fetch "$browser" || finish 26
git clone -q --no-checkout "$(git -C "$here" rev-parse --show-toplevel)" "$work/app" && cd "$work/app" || finish 20
git cat-file -e "$commit^{commit}" 2>/dev/null || git fetch -q https://github.com/Harsha0912/recall.git "$commit" || finish 21
git -c advice.detachedHead=false checkout -q --detach "$commit" || finish 21
echo "APP $(git rev-parse HEAD) TOOLS $(git -C "$here" rev-parse HEAD)"
RECALL_SIGN_IDENTITY=- scripts/build-app.sh > "$work/build.log" 2>&1 || { grep error "$work/build.log" | head; finish 23; }
xcrun swiftc -O -swift-version 5 "$here/map.swift" -o "$work/tool" 2>&1 | grep error: && finish 25
/usr/bin/python3 -B "$here/kept.py" "$work" "$work/app/build/Recall.app" "$browser" "$binary" "$commit" "${@:4}" 2>&1
finish $?
