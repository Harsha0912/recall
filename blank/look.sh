#!/bin/bash
set -u -o pipefail
here=$(cd "$(dirname "$0")" && pwd); out=$1; mkdir -p "$out"; p=$(mktemp -d /private/tmp/blank.XXXXXX)
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "Only for a GitHub Mac"; exit 2; }
echo "MAC macOS $(sw_vers -productVersion), Safari $(defaults read /Applications/Safari.app/Contents/Info CFBundleShortVersionString), graphics: $(system_profiler SPDisplaysDataType | grep -E 'Chipset|Metal' | tr -s ' ' | tr '\n' ' '), reduce motion $(defaults read com.apple.universalaccess reduceMotion 2>/dev/null), reduce transparency $(defaults read com.apple.universalaccess reduceTransparency 2>/dev/null)"
swiftc -O "$here/look.swift" -o "$p/look" || exit 4
site=https://recall-memory.com; mkdir -p "$p/www/full/fonts" "$p/www/full/media"
for f in site.css sky.js demo.js site.js days.js fonts/caslon.woff2 fonts/instrument.woff2 media/recall.png media/recall-film.jpg media/favicon.png; do curl -fsS "$site/$f" -o "$p/www/full/$f" || echo "missing $f"; done
curl -fsS "$site/" -o "$p/www/full/index.html"
make() { cp -R "$p/www/full" "$p/www/$1"; }
make nosky; sed -i '' '/src="sky.js"/d' "$p/www/nosky/index.html"
make noscript; sed -i '' '/<script defer/d' "$p/www/noscript/index.html"
make missinggl; make lostgl
/usr/bin/python3 -I - "$p/www" <<'P'
import sys
root = sys.argv[1]
wrap = "<script>const real=HTMLCanvasElement.prototype.getContext;HTMLCanvasElement.prototype.getContext=function(kind,...rest){%s};</script>"
for name, body in (("missinggl", "return String(kind).startsWith('webgl')?null:real.call(this,kind,...rest)"),
                   ("lostgl", "const g=real.call(this,kind,...rest);if(g&&String(kind).startsWith('webgl'))setTimeout(()=>g.getExtension('WEBGL_lose_context')?.loseContext(),4000);return g")):
    path = f"{root}/{name}/index.html"; text = open(path).read(); assert text.count("<head>") == 1
    open(path, "w").write(text.replace("<head>", "<head>" + wrap % body))
P
make noblur; sed -i '' -E 's/(-webkit-)?backdrop-filter:[^;}]*;?//g' "$p/www/noblur/site.css"
make nofixed; sed -i '' -E 's/position: ?(fixed|sticky)/position: absolute/g' "$p/www/nofixed/site.css"
make nocss; sed -i '' '/rel="stylesheet"/d' "$p/www/nocss/index.html"
make nothing; sed -i '' -e '/<script defer/d' -e '/rel="stylesheet"/d' "$p/www/nothing/index.html"
printf '<!doctype html><title>Plain</title><body style="background:#246"><h1 style="color:#fff;font:80px sans-serif">Plain page</h1>' > "$p/www/plain.html"
printf '<!doctype html><title>GL</title><body><h1>Before</h1><canvas width=800 height=300></canvas><script>const g=document.querySelector("canvas").getContext("webgl2");document.querySelector("h1").textContent="WebGL "+(g?"yes "+g.getParameter(g.RENDERER):"no");if(g){g.clearColor(1,.3,.1,1);g.clear(g.COLOR_BUFFER_BIT)}</script>' > "$p/www/gl.html"
(cd "$p/www" && exec python3 -I -m http.server 8765 --bind 127.0.0.1 > /dev/null 2>&1) & server=$!; sleep 2
local=http://127.0.0.1:8765
page() {
  open -a "$1" "$3"; sleep "${4:-10}"; screencapture -x "$out/$2.png"; echo "$1 $2: $("$p/look" "$out/$2.png")"
  osascript -e "tell application \"$1\" to close every window" > /dev/null 2>&1; sleep 1
}
page Safari 01-warm "$local/plain.html" 15
page Safari 02-plain "$local/plain.html"
page Safari 03-example https://example.com
page Safari 04-apple https://www.apple.com
page Safari 05-github https://github.com/Harsha0912/recall
page Safari 06-recall "$site"
page Safari 07-recall-privacy "$site/privacy"
page Safari 08-gl "$local/gl.html"
for v in full nosky missinggl lostgl noscript noblur nofixed nocss nothing; do page Safari "09-$v" "$local/$v/"; done
page Safari 10-recall-again "$site" 25
open -na "Google Chrome" --args --no-first-run --no-default-browser-check about:blank; sleep 6
page "Google Chrome" 11-chrome-recall "$site" 12
page "Google Chrome" 12-chrome-gl "$local/gl.html" 8
kill "$server"; exit 0
