{
exec < /dev/null
set -u -o pipefail
[ "$(sysctl -n kern.hv_vmm_present 2>/dev/null)" = 1 ] || { echo "Only for cloud Macs. Nothing was started."; exit 3; }
export RECALL_CLOUD_JOB=1
began=$(date +%s); last=$((began + 2300)); w="$OUT/work"
mkdir -p "$w/models" "$w/Pages.app/Contents/MacOS"
cp "$TOOLS"/pages.swift "$TOOLS"/probe.py "$TOOLS"/key.py "$w/"
cp "$TOOLS/Pages-Info.plist" "$w/Pages.app/Contents/Info.plist"
xcrun swiftc -swift-version 5 "$w/pages.swift" -o "$w/Pages.app/Contents/MacOS/Pages" > "$w/pages.log" 2>&1 &
pages=$!
/usr/bin/python3 -B "$w/key.py" || { echo "KEY NOT SET"; exit 12; }
RECALL_SIGN_IDENTITY=- scripts/build-app.sh > "$w/build.log" 2>&1 || { echo "APP NOT BUILT"; grep -E "error|Error" "$w/build.log" | head -20; tail -15 "$w/build.log"; exit 13; }
wait "$pages" || { echo "PAGES NOT BUILT"; grep error "$w/pages.log" | head -20; exit 11; }
echo "APP BUILT after $(($(date +%s) - began)) s, version $(plutil -extract CFBundleShortVersionString raw build/Recall.app/Contents/Info.plist)"
[ $((last - $(date +%s))) -gt 900 ] || { echo "NO TIME LEFT"; exit 14; }
/usr/bin/python3 -B "$w/probe.py" "$w" "$PWD/build/Recall.app" "$last" "$((RUN + 1))"
echo "PROBE EXIT $?"
exit 0
}
