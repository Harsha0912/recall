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
        if d["name"] == "iPhone 17": found.append(((int(m[1]), int(m[2])), d["udid"], f"iPhone-17-iOS-{m[1]}.{m[2]}"))
print(*max(found)[1:])
P
)"
site=https://recall-memory.com; mkdir -p "$p/www/full/fonts" "$p/www/full/media"
for f in site.css sky.js demo.js site.js days.js fonts/caslon.woff2 fonts/instrument.woff2 media/recall.png media/recall-film.jpg media/year.jpg media/favicon.png; do curl -fsS "$site/$f" -o "$p/www/full/$f" || echo "missing $f"; done
curl -fsS "$site/" -o "$p/www/full/index.html"
cp -R "$p/www/full" "$p/www/nosky"; sed -i '' '/src="sky.js"/d' "$p/www/nosky/index.html"
cp -R "$p/www/full" "$p/www/lostgl"
python3 -I - "$p/www/lostgl/index.html" <<'P'
import sys
path = sys.argv[1]; text = open(path).read(); assert text.count("<head>") == 1
open(path, "w").write(text.replace("<head>", "<head><script>const real=HTMLCanvasElement.prototype.getContext;HTMLCanvasElement.prototype.getContext=function(kind,...rest){const g=real.call(this,kind,...rest);if(g&&String(kind).startsWith('webgl'))setTimeout(()=>g.getExtension('WEBGL_lose_context')?.loseContext(),8000);return g};</script>"))
P
(cd "$p/www" && exec python3 -I -m http.server 8765 --bind 127.0.0.1 > "$p/served.txt" 2>&1) & server=$!
echo "PHONE $name"; xcrun simctl boot "$id"; xcrun simctl bootstatus "$id" -b > /dev/null; sleep 60; echo "LOAD $(uptime | sed 's/.*load/load/')"
page() {
  local began=$SECONDS state n=0; xcrun simctl openurl "$id" "$2"
  while [ $((SECONDS - began)) -lt "$3" ]; do
    sleep 5; xcrun simctl io "$id" screenshot "$p/now.png" > /dev/null 2>&1; state=$("$p/look" "$p/now.png")
    case "$state" in *DRAWN) n=$((n + 1)); [ $n = 1 ] && echo "$1: first drawn after at most $((SECONDS - began)) s"; [ $n -ge 3 ] && break;; esac
  done
  cp "$p/now.png" "$out/$1.png"; echo "$1 after $((SECONDS - began)) s: $state"
}
page 1-example https://example.com 240
page 2-apple https://www.apple.com 180
page 3-recall "$site" 300
page 4-github https://github.com/Harsha0912/recall 180
page 5-recall-again "$site" 180
page 6-local-full http://127.0.0.1:8765/full/ 120
page 7-local-nosky http://127.0.0.1:8765/nosky/ 120
page 8-local-lostgl http://127.0.0.1:8765/lostgl/ 60
sleep 15; xcrun simctl io "$id" screenshot "$out/8-local-lostgl-later.png" > /dev/null 2>&1; echo "8-local-lostgl-later: $("$p/look" "$out/8-local-lostgl-later.png")"
echo "LOAD $(uptime | sed 's/.*load/load/')"; kill "$server"; xcrun simctl shutdown "$id"; exit 0
