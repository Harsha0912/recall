#!/bin/bash
set -u -o pipefail
here=$(cd "$(dirname "$0")" && pwd); out=$1; kind=$2; mkdir -p "$out"; p=$(mktemp -d /private/tmp/line.XXXXXX)
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "Only for a GitHub Mac"; exit 2; }
swiftc -O "$here/look.swift" -o "$p/look" || exit 4
site=https://recall-memory.com; mkdir -p "$p/www/before/fonts" "$p/www/before/media"
for f in site.css sky.js demo.js site.js days.js fonts/caslon.woff2 fonts/instrument.woff2 media/recall.png media/recall-film.jpg media/year.jpg media/favicon.png; do curl -fsS "$site/$f" -o "$p/www/before/$f" || echo "missing $f"; done
curl -fsS "$site/" -o "$p/www/before/index.html"
cp -R "$p/www/before" "$p/www/after"
python3 -I "$here/apply.py" "$p/www/after/index.html" "$p/www/after/site.css" "$p/www/after/site.js" || exit 5
(cd "$p/www" && exec python3 -I -m http.server 8765 --bind 127.0.0.1 > "$p/served.txt" 2>&1) &
server=$!; local=http://127.0.0.1:8765; sleep 2; bad=0

if [ "$kind" = mac ]; then
  echo "MAC macOS $(sw_vers -productVersion)"
  for v in before after; do for place in "" "#install"; do
    name="mac-$v${place:+-install}"; open -a Safari "$local/$v/$place"; sleep 14
    screencapture -x "$out/$name.png"; echo "$name: $("$p/look" "$out/$name.png")"
  done; done
  kill "$server"; exit 0
fi

mkdir "$p/InApp.app"; sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
xcrun --sdk iphonesimulator swiftc -parse-as-library -swift-version 5 -target arm64-apple-ios26.0-simulator -sdk "$sdk" "$here/line.swift" -o "$p/InApp.app/InApp" || exit 6
cat > "$p/InApp.app/Info.plist" <<'L'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>example.line</string><key>CFBundleExecutable</key><string>InApp</string><key>CFBundleName</key><string>InApp</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleVersion</key><string>1</string><key>CFBundleShortVersionString</key><string>1</string><key>MinimumOSVersion</key><string>26.0</string><key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array><key>UILaunchScreen</key><dict/><key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict></dict></plist>
L
codesign -f -s - "$p/InApp.app" 2>/dev/null

xcrun simctl list -j > "$p/list.json"
python3 -I - "$p/list.json" > "$p/phones.txt" <<'P'
import json, sys
d = json.load(open(sys.argv[1]))
systems = sorted((r for r in d["runtimes"] if r.get("isAvailable") and "SimRuntime.iOS-" in r["identifier"]), key=lambda r: [int(x) for x in r["version"].split(".")], reverse=True)
kinds = {t["name"]: t["identifier"] for t in d["devicetypes"]}
for name in ("iPhone SE (3rd generation)", "iPhone 17", "iPad (A16)", "iPhone Duo"):
    r = next((r for r in systems if kinds.get(name) in {t["identifier"] for t in r.get("supportedDeviceTypes", [])}), None)
    if r: print(kinds[name], r["identifier"], name.split("(")[0].strip().replace(" ", "-") + "-iOS-" + r["version"], sep="|")
P
cat "$p/phones.txt"; [ -s "$p/phones.txt" ] || exit 7

one() {
  local id=$1 name=$2 v=$3 seen=0 line; xcrun simctl terminate "$id" example.line > /dev/null 2>&1
  xcrun simctl launch --console-pty "$id" example.line "$local/$v/" > "$p/app.txt" 2>&1 < /dev/null &
  for _ in $(seq 240); do
    while IFS= read -r line; do
      seen=$((seen + 1)); echo "$name $v: $line"
      case "$line" in
        *"APP shot "*) sleep 2; xcrun simctl io "$id" screenshot "$out/$name-$v-$(echo "$line" | tr -d '\r' | awk '{print $3}').png" > /dev/null 2>&1 < /dev/null ;;
        *"APP end"*) return 0 ;;
      esac
    done < <(grep -a '^APP' "$p/app.txt" | tail -n +$((seen + 1)))
    sleep 0.5
  done
  echo "$name $v: didn't end"; return 1
}
while IFS='|' read -r type runtime name; do
  id=$(xcrun simctl create "walk-$name" "$type" "$runtime") || { bad=1; continue; }
  xcrun simctl boot "$id" < /dev/null; xcrun simctl bootstatus "$id" -b > /dev/null < /dev/null; sleep 20
  xcrun simctl install "$id" "$p/InApp.app" < /dev/null
  for v in before after; do one "$id" "$name" "$v" || bad=1; done
  xcrun simctl openurl "$id" "$local/after/#install" < /dev/null; sleep 40
  xcrun simctl io "$id" screenshot "$out/$name-after-safari.png" > /dev/null 2>&1 < /dev/null; echo "$name Safari: $("$p/look" "$out/$name-after-safari.png")"
  xcrun simctl shutdown "$id" < /dev/null
done < "$p/phones.txt"
kill "$server"; exit "$bad"
