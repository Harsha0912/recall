#!/bin/bash
set -u -o pipefail
here=$(cd "$(dirname "$0")" && pwd); out=$1; mkdir -p "$out"; p=$(mktemp -d /private/tmp/phone.XXXXXX)
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "Only for a GitHub Mac"; exit 2; }
swiftc -O "$here/look.swift" -o "$p/look" || exit 4
xcrun simctl list devices available -j > "$p/list.json"
read -r id name <<< "$(python3 -I - "$p/list.json" <<'P'
import json, re, sys
found = []
for runtime, devices in json.load(open(sys.argv[1]))["devices"].items():
    m = re.search(r"iOS-(\d+)-(\d+)", runtime)
    for d in devices if m else []:
        if d["name"] in ("iPhone 17", "iPhone 16", "iPhone 17e"): found.append(((int(m[1]), int(m[2])), d["name"] == "iPhone 17", d["udid"], f"{d['name'].replace(' ', '-')}-iOS-{m[1]}.{m[2]}"))
print(*max(found)[2:])
P
)"
echo "PHONE $name"; xcrun simctl boot "$id"; xcrun simctl bootstatus "$id" -b > /dev/null; sleep 5
shot() { xcrun simctl io "$id" screenshot "$out/$1.png" > /dev/null 2>&1; echo "$1: $("$p/look" "$out/$1.png")"; }
xcrun simctl openurl "$id" https://example.com; sleep 25; shot 0-warm
xcrun simctl openurl "$id" https://recall-memory.com; sleep 1; shot 1-safari-at-1s; sleep 1; shot 2-safari-at-2s; sleep 3; shot 3-safari-at-5s; sleep 7; shot 4-safari-at-12s
xcrun simctl openurl "$id" "https://recall-memory.com/#install"; sleep 6; shot 5-safari-install
xcrun simctl openurl "$id" https://github.com/Harsha0912/recall/releases/latest/download/Recall.dmg; sleep 10; shot 6-safari-download-link
xcrun simctl terminate "$id" com.apple.mobilesafari
mkdir "$p/InApp.app"; sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
xcrun --sdk iphonesimulator swiftc -parse-as-library -swift-version 5 -target arm64-apple-ios26.0-simulator -sdk "$sdk" "$here/phone/app.swift" -o "$p/InApp.app/InApp" || exit 5
cat > "$p/InApp.app/Info.plist" <<'L'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>example.inapp</string><key>CFBundleExecutable</key><string>InApp</string><key>CFBundleName</key><string>InApp</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleVersion</key><string>1</string><key>CFBundleShortVersionString</key><string>1</string><key>MinimumOSVersion</key><string>26.0</string><key>UILaunchScreen</key><dict/></dict></plist>
L
codesign -f -s - "$p/InApp.app" 2>/dev/null; xcrun simctl install "$id" "$p/InApp.app"
xcrun simctl launch --console-pty "$id" example.inapp > "$p/app.txt" 2>&1 & 
seen=0
for i in $(seq 200); do
  while IFS= read -r line; do seen=$((seen + 1)); echo "$line"; case "$line" in *"APP part "*) sleep 1.5; shot "7-inapp-$(echo "$line" | tr -d '\r' | awk '{print $3}')";; *"APP end"*) xcrun simctl shutdown "$id"; exit 0;; esac; done < <(grep '^APP' "$p/app.txt" | tail -n +$((seen + 1)))
  sleep 0.5
done
echo "the in-app part didn't end"; exit 1
