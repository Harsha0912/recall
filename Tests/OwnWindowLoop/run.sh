#!/bin/bash
{
set -u -o pipefail
[ $# -ge 3 ] || { echo "Usage: Tests/OwnWindowLoop/run.sh EMPTY_FOLDER MODES COMMIT [COMMIT]"; exit 2; }
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
work=$1 modes=$2
shift 2
here=$(cd "$(dirname "$0")" && pwd)
top=$(git -C "$here" rev-parse --show-toplevel)
finish() { echo "OWN WINDOW LOOP FINISHED $1 AT $(date +%s)"; exit "$1"; }
lim() { local seconds=$1; shift; perl -e 'alarm shift; exec @ARGV' "$seconds" "$@"; }
mkdir -p "$work/apps" "$work/pack" || finish 20
echo "START $(date +%s) MACOS $(sw_vers -productVersion) TOOLS $(git -C "$here" rev-parse HEAD)"
wrong=0
for name in stage drive check; do
    xcrun swiftc -O -swift-version 5 "$here/$name.swift" -o "$work/$name" > "$work/$name.log" 2>&1 &
done
wait
for name in stage drive check; do
    [ -x "$work/$name" ] || { grep error: "$work/$name.log" | head -20; wrong=1; }
done
[ "$wrong" = 0 ] || finish 25
xcrun clang -fobjc-arc -dynamiclib -framework Foundation -framework ScreenCaptureKit "$here/slow.m" -o "$work/slow.dylib" || finish 25
codesign -f -s - "$work/slow.dylib" 2>/dev/null
echo "TOOLS BUILT $(date +%s)"
git clone -q --no-checkout "$top" "$work/app" && cd "$work/app" || finish 20
counting=0
[ "$modes" = count ] && { counting=1; modes=lists; }
[ "$modes" = given ] && counting=1
patch_copy() {
    /usr/bin/python3 - "$here/Lists" <<'PATCH'
import sys
p = "Sources/RecallKeychain/KeychainKeyStore.swift"
s = open(p).read()
line = "    public func readKey(named name: KeyName) throws -> Data? {\n"
assert s.count(line) == 1
extra = '        if service.hasPrefix("invalid.recall.window") {\n            return Data((0..<32).map { UInt8(truncatingIfNeeded: $0 &+ name.rawValue.count) })\n        }\n'
open(p, "w").write(s.replace(line, line + extra))
p = "Package.swift"
s = open(p).read()
line = '        .testTarget(name: "RecallCoreTests", dependencies: ["RecallCore"]),\n'
assert s.count(line) == 1
target = '        .executableTarget(name: "ListCount", dependencies: ["RecallStorage", "RecallCore"], path: "ListCount", swiftSettings: [.swiftLanguageMode(.v5)]),\n'
open(p, "w").write(s.replace(line, target + line))
PATCH
    rm -rf ListCount && cp -R "$here/Lists" ListCount && mv ListCount/ListGiver.swift Sources/RecallStorage/ListGiver.swift
}
for commit in "$@"; do
    git checkout -q -- . 2>/dev/null
    rm -rf ListCount Sources/RecallStorage/ListGiver.swift
    git cat-file -e "$commit^{commit}" 2>/dev/null || git fetch -q https://github.com/Harsha0912/recall.git "$commit" || finish 21
    git -c advice.detachedHead=false checkout -q --detach "$commit" || finish 21
    if [ "$counting" = 1 ]; then patch_copy || finish 24; fi
    RECALL_SIGN_IDENTITY=- lim 1500 scripts/build-app.sh < /dev/null > "$work/build.log" 2>&1 || { grep error: "$work/build.log" | head; tail -5 "$work/build.log"; finish 23; }
    short=$(git rev-parse --short=9 HEAD)
    mkdir -p "$work/apps/$short" && cp -R build/Recall.app "$work/apps/$short/Recall.app" || finish 23
    if [ "$counting" = 1 ]; then
        lim 900 swift build -c release --product ListCount > "$work/count.log" 2>&1 || { grep error: "$work/count.log" | head; finish 24; }
        cp -R "$(swift build -c release --show-bin-path)" "$work/count-$short" || finish 24
    fi
    echo "BUILT $(git rev-parse HEAD) $(date +%s)"
done
killall NotificationCenter 2>/dev/null
for commit in "$@"; do
    short=$(git rev-parse --short=9 "$commit")
    rm -f "$work/filter-log.jsonl"
    lim 1800 /usr/bin/python3 -B "$here/run.py" "$work" "$work/apps/$short/Recall.app" "$short" "$modes" 2>&1
    pkill -x RecallApp; pkill -x stage; sleep 2
    [ "$counting" = 1 ] && lim 300 "$work/count-$short/ListCount" "$work/data-$short" org.example.secret 2>&1 | tail -400
    cp "$work/result-$short.json.gz" "$work/pack/" 2>/dev/null
    mkdir -p "$work/pack/$short"
    if [ -d "$work/pairs-$short" ]; then
        mkdir -p "$work/pack/$short/pairs"
        cp "$work/pairs-$short"/times.txt "$work/pack/$short/pairs/"
        for picture in "$work/pairs-$short"/*.jpg "$work/pairs-$short"/*.png; do
            sips -s format jpeg -s formatOptions 65 "$picture" --out "$work/pack/$short/pairs/$(basename "${picture%.*}").jpg" > /dev/null 2>&1
        done
    fi
    small() { [ -f "$1" ] && sips -Z 520 -s format jpeg -s formatOptions 35 "$1" --out "$work/pack/$short/$2.jpg" > /dev/null 2>&1; }
    case "$modes" in *rest*) small "$work/shots-$short/stopped.png" stopped; continue ;; esac
    for name in after-setup marker-settings secret-page stopped; do small "$work/shots-$short/$name.png" "$name"; done
    for picture in $(ls "$work/shots-$short"/1-[1-6]-*.png 2>/dev/null | grep -v bare); do small "$picture" "truth-$(basename "$picture" .png)"; done
    case "$modes" in *timeline*|*pages*|*moved*) for picture in $(ls "$work/shots-$short"/[1-9]-*.png 2>/dev/null | grep -v bare | head -45); do small "$picture" "scene-$(basename "$picture" .png)"; done ;; esac
    for scene in 0 1 2; do
        total=$(ls "$work/frames-$short-$scene" 2>/dev/null | wc -l | tr -d ' ')
        every=$((total / 9 + 1)) count=0
        for picture in $(ls -v "$work/frames-$short-$scene"/*.jpg 2>/dev/null); do
            count=$((count + 1))
            [ $((count % every)) = 0 ] && small "$picture" "frame-$scene-$(basename "$picture" .jpg)"
        done
    done
done
mkdir -p /private/tmp/ownwindowparts
tar -C "$work/pack" -cf "$work/all.tar" . && split -b 15600 "$work/all.tar" /private/tmp/ownwindowparts/part-
echo "TAR $(shasum -a 256 "$work/all.tar" | cut -d' ' -f1) PARTS $(ls /private/tmp/ownwindowparts | wc -l | tr -d ' ') BYTES $(stat -f %z "$work/all.tar")"
finish 0
}
