#!/bin/bash
set -u -o pipefail
[ $# = 3 ] || { echo "Usage: Tests/PromiseRun/promises.sh PART-SETTINGS COMMIT EMPTY_FOLDER"; exit 2; }
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
part=${1%-*} settings=${1##*-} commit=$2 work=$3 binary=
here=$(cd "$(dirname "$0")" && pwd)
finish() { echo "TOGETHER FINISHED $1 AT $(date +%s)"; exit "$1"; }
case $settings in fresh|like) ;; *) finish 2 ;; esac
mkdir -p "$work" || finish 20
echo "START $(date +%s) CPUS $(sysctl -n hw.ncpu) MEM_GB $(($(sysctl -n hw.memsize) / 1073741824)) MACOS $(sw_vers -productVersion) PART $part $settings"
. "$here/browsers.sh"
case $part in apps|safari) ;; *) fetch "$part" || finish 27 ;; esac
git clone -q --no-checkout "$(git -C "$here" rev-parse --show-toplevel)" "$work/app" && cd "$work/app" || finish 20
git cat-file -e "$commit^{commit}" 2>/dev/null || git fetch -q https://github.com/Harsha0912/recall.git "$commit" || finish 21
git -c advice.detachedHead=false checkout -q --detach "$commit" || finish 21
echo "APP $(git rev-parse HEAD) TOOLS $(git -C "$here" rev-parse HEAD)"
began=$(date +%s)
RECALL_SIGN_IDENTITY=- scripts/build-app.sh > "$work/build.log" 2>&1 || { grep error "$work/build.log" | head; tail -5 "$work/build.log"; finish 23; }
echo "BUILD SECONDS $(($(date +%s) - began))"
xcrun swiftc -O -swift-version 5 "$here/tool.swift" -o "$work/tool" 2>&1 | grep error: && finish 25
for pair in Notes:test.example.notes Vault:test.example.vault Diary:test.example.diary Keeper:com.bitwarden.desktop; do
    name=${pair%:*} bundle="$work/${pair%:*}.app/Contents"
    mkdir -p "$bundle/MacOS"
    cp "$work/tool" "$bundle/MacOS/$name"
    /usr/bin/plutil -create xml1 "$bundle/Info.plist"
    for entry in "CFBundleIdentifier ${pair#*:}" "CFBundleName $name" "CFBundleExecutable $name" "CFBundlePackageType APPL"; do
        /usr/bin/plutil -insert "${entry% *}" -string "${entry#* }" "$bundle/Info.plist"
    done
done
/usr/bin/python3 -B "$here/promises.py" "$work" "$work/app/build/Recall.app" "$commit" "$part" "$settings" "$binary" 2>&1
finish $?
