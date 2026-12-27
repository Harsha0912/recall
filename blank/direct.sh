#!/bin/bash
set -u -o pipefail
here=$(cd "$(dirname "$0")" && pwd); out=$1; mkdir -p "$out/pics"; p=$(mktemp -d /private/tmp/direct.XXXXXX)
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "Only for a GitHub Mac"; exit 2; }
[ ! -e "$HOME/Downloads/Recall.dmg" ] || { echo "Not a fresh Mac"; exit 3; }
echo "MAC macOS $(sw_vers -productVersion)"
swiftc -swift-version 5 -O "$here/../stranger/drive.swift" -o "$p/drive" 2> "$p/swift.txt" || { grep error: "$p/swift.txt"; exit 4; }
site=https://recall-memory.com; mkdir -p "$p/www/fonts" "$p/www/media"
for f in site.css sky.js demo.js site.js days.js fonts/caslon.woff2 fonts/instrument.woff2 media/recall.png media/recall-film.jpg media/year.jpg media/favicon.png; do curl -fsS "$site/$f" -o "$p/www/$f" || echo "missing $f"; done
curl -fsS "$site/" -o "$p/www/index.html"
python3 -I "$here/apply.py" "$p/www/index.html" "$p/www/site.css" "$p/www/site.js" && python3 -I "$here/direct.py" "$p/www/site.js" || exit 5
(cd "$p/www" && exec python3 -I -m http.server 8765 --bind 127.0.0.1 > /dev/null 2>&1) &
server=$!; sleep 2
WALK_DIR="$out" WALK_SITE=http://127.0.0.1:8765/ perl -e 'alarm shift; exec @ARGV' 240 "$p/drive" direct > "$p/driver.txt" 2>&1 < /dev/null; echo "DRIVER $?"
grep -E '^EVT' "$p/driver.txt" | cut -f3-
sleep 2; ls -la "$HOME/Downloads" | grep -i recall; n=$(ls "$HOME/Downloads" | grep -ci '^Recall.*\.dmg$')
kill "$server"; echo "FILES $n"; [ "$n" = 1 ]
