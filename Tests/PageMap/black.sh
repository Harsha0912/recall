#!/bin/bash
set -u -o pipefail
[ $# = 4 ] || { echo "Usage: Tests/PageMap/black.sh FIRST_COMMIT SECOND_COMMIT ORDER EMPTY_FOLDER"; exit 2; }
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
first=$1 second=$2 order=$3 work=$4
here=$(cd "$(dirname "$0")" && pwd)
finish() { echo "TOGETHER FINISHED $1 AT $(date +%s)"; exit "$1"; }
mkdir -p "$work/apps" || finish 20
echo "START $(date +%s) MACOS $(sw_vers -productVersion) TOOLS $(git -C "$here" rev-parse HEAD)"
xcrun swiftc -O -swift-version 5 "$here/map.swift" -o "$work/tool" 2>&1 | grep error: && finish 25
xcrun swiftc -O -swift-version 5 "$here/bare.swift" -o "$work/bare" 2>&1 | grep error: && finish 25
/usr/bin/python3 -B "$here/black.py" "$work" first 2>&1 || finish 9
git clone -q --no-checkout "$(git -C "$here" rev-parse --show-toplevel)" "$work/app" && cd "$work/app" || finish 20
for commit in "$first" "$second"; do
    git cat-file -e "$commit^{commit}" 2>/dev/null || git fetch -q https://github.com/Harsha0912/recall.git "$commit" || finish 21
    git -c advice.detachedHead=false checkout -q --detach "$commit" || finish 21
    RECALL_SIGN_IDENTITY=- scripts/build-app.sh > "$work/build.log" 2>&1 || { grep error "$work/build.log" | head; tail -5 "$work/build.log"; finish 23; }
    cp -R build/Recall.app "$work/apps/$commit.app" || finish 23
    echo "BUILT $(git rev-parse HEAD) $(date +%s)"
done
if [ "$order" = one ] || [ "$order" = three ]; then set -- "$first" "$second"; else set -- "$second" "$first"; fi
/usr/bin/python3 -B "$here/black.py" "$work" "$@" 2>&1
finish $?
