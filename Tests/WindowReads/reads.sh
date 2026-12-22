#!/bin/bash
set -u -o pipefail
[ "${PERF_CLOUD_MAC:-}" = 1 ] || { echo "Only for cloud Macs."; exit 3; }
work=$(mktemp -d /private/tmp/windowreads.XXXXXX)
here=$(cd "$(dirname "$0")" && pwd)
cd "$here/../.." || exit 2
began=$(date +%s); rc=0
echo "START $began CPUS $(sysctl -n hw.ncpu) MACOS $(sw_vers -productVersion) COMMIT $(git rev-parse HEAD)"
swift build --disable-keychain -c release -Xswiftc -enable-testing --product WindowReads < /dev/null > "$work/build.log" 2>&1 || { grep error: "$work/build.log" | sort -u | head; echo "BUILD FAILED"; exit 4; }
echo "BUILT AFTER $(($(date +%s) - began)) s"
[ -d "/Applications/Google Chrome.app" ] || { echo "NO CHROME"; exit 6; }
mkdir "$work/pages"
/usr/bin/python3 -I - "$work/pages" <<'P'
import pathlib, random, sys
r = random.Random(4)
words = "river table window letter garden engine paper summer bridge market coffee signal".split()
line = lambda n: " ".join(r.choice(words) for _ in range(n))
for page in range(10):
    body = "".join(f"<h2>{line(4)}</h2><p>{line(40)} <a href='#{part}'>{line(3)}</a></p>" for part in range(60))
    pathlib.Path(sys.argv[1], f"page{page}.html").write_text(f"<!doctype html><meta charset=utf-8><title>Page {page} {line(3)}</title>{body}")
P
/usr/bin/python3 -I -u -m http.server 8766 --bind 127.0.0.1 --directory "$work/pages" < /dev/null > "$work/server.log" 2>&1 & server=$!
sleep 1
chrome() { "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --user-data-dir="$work/profile" --no-first-run --no-default-browser-check --new-window --window-position=$((20 + $1 * 30)),$((40 + $1 * 25)) --window-size=900,600 "http://127.0.0.1:8766/page$1.html" < /dev/null > /dev/null 2>&1 & }
open=0
for count in 3 6 10; do
  while [ $open -lt $count ]; do chrome $open; open=$((open + 1)); sleep 2; [ $open = 1 ] && sleep 6; done
  sleep 5
  .build/release/WindowReads com.google.Chrome $count < /dev/null || { echo "RUN $count EXIT $?"; rc=5; }
done
pkill -f "$work/profile"; kill $server
rm -rf "$work"
echo "END AFTER $(($(date +%s) - began)) s CHECK_EXIT=$rc"
exit $rc
