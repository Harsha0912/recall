#!/bin/bash
set -u -o pipefail
b="$1"; out="$2"; mkdir -p "$out"
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "Only for GitHub's Macs."; exit 3; }
export PERF_CLOUD_MAC=1
p=$(mktemp -d "${TMPDIR:-/tmp}/reading.XXXXXX"); mkdir -p "$p/web" "$p/mount" "$p/apps" "$p/profile"
export PERF_DIR="$p/data"; mkdir -p "$PERF_DIR"
results="$p/results.txt"; : > "$results"; rc=0; step=0
cat > "$p/cert.pem" <<'CERT'
-----BEGIN CERTIFICATE-----
MIIDoDCCAggCCQDYaqzv0ZHS5DANBgkqhkiG9w0BAQsFADASMRAwDgYDVQQDDAdy
ZXN1bHRzMB4XDTI2MTIyMzAwMDQzNFoXDTI3MDEyMjAwMDQzNFowEjEQMA4GA1UE
AwwHcmVzdWx0czCCAaIwDQYJKoZIhvcNAQEBBQADggGPADCCAYoCggGBALek8uzU
nd3csjqnHIaE2rjvhsI74I1/jR+tpJ8Tn4hWs+QFQPq+Gm3cXayodyNbEJAB1ORf
WjQ/2KTxfQt2Bb1kecbqbKMGtjRloePUAwDulppRWNXL2lO6j6UXBvqZXpIWBjNF
cpnAShWErY2NTbyZ53w49KLJMRTy8FRVtgcavQuKz0K8eF7A+YJU/2IrciJI0IQW
+q3zX8n1RjG4ZHwcd5yKOsl06nw/bMBHMQ56W0EQs/N23pjt8EOfrrbbBbEeME1i
NtJ0SSzBzsOtp1P6Tup8ECHMP4Jq+wZTIj5baJxkg5S0CwwHnW5JBsDUmLa139sw
LYbrXMAskePisOpc0VJnKJXpaFlNHvCvggVIMGTNGj4+NZ/Wsxn+RkzqQu7hr3hW
KA7QScCHekKAhAtjTQhLOouhkI1Zesoch2KVJrHIOuZnXHpHzdMCmdQbigFCPemh
OgUR2ErC5qC+AfSEjSu48/WBRgETIgsQiun5ZBVg7pnTyG3Du4+eUSWk5wIDAQAB
MA0GCSqGSIb3DQEBCwUAA4IBgQB+5oOYBn9u88wbhj1iYodaJ6h8Osm9odY6fZnq
5vUtlJpCTPUxZ1tkcWeZ39kSKAYrv5lI/ubKUzU6MYdNzZ1z2aAiMsut96KqvKA4
ywNRXrebMbdrkVtLYI2NX5HJm6yrvXHyR3wFWLjdsAoZx21yuM/4pJbZNesjY96a
lJXHa20phtcV+l8ESyImcL9Sy+7YbM+rqbTPBZLa8F0a7+BX5TkzFt+IuknQD3rP
xB2n54qVU+Dq2XwOHcMLr+bBaruMIhY6BfiOLnZPK1bvPRR34IHR4Yjkaj1RWn80
oszGDS6n9nDuuj9Eaa4Xv6U7AunCGbo2J7UYQ+rDmVPMcCAf/EFFDwEH6I0PAz1q
N7c/snnrB+DFYl2FDdEzEsliVjUVPrmpWDp/QgJ8IpU3NYUAKIwrOrOJcp6DoZrw
aSjCtXqnSJBr+LUEfRdL8t4E0oeHvoUEwvdEAVqzfoIq3ZfhF8uq9i4SmT6YWjfq
XVo6ifw3+1chp0+MMsb6amHsTks=
-----END CERTIFICATE-----
CERT
c() {
  step=$((step+1))
  "$b" "$@" < /dev/null > "$p/run.log" 2>&1 & q=$!
  for _ in $(seq 1 60); do kill -0 $q 2>/dev/null || break; sleep 1; done
  if kill -0 $q 2>/dev/null; then kill -9 $q; echo "STEP $step timed out"; echo "TIMED OUT $*" >> "$results"; rc=27; fi
  wait $q 2>/dev/null; code=$?
  echo "AT $(date +%T)" >> "$results"
  if [ "$code" -eq 0 ]; then grep '^PERF' "$p/run.log" | cut -c6-1800 >> "$results"; else cat "$p/run.log" >> "$results"; rc=26; fi
  echo "STEP $step exit $code"
}
w() { c "web:$1" "$2"; }
{ sw_vers -productVersion; } >> "$results"
/usr/bin/python3 -I - "$p" <<'MAKE'
import sys
p = sys.argv[1]
def page(name, title, first):
    rows = "".join(f"<p style='margin:4px'>MARK{n}END {first} notes</p>" for n in range(10, 35))
    open(f"{p}/web/{name}", "w").write(f"<!doctype html><meta charset=utf-8><title>{title}</title>{rows}")
open(f"{p}/web/plain.html", "w").write("<!doctype html><meta charset=utf-8><p>MARK10END MARK11END no title</p>")
open(f"{p}/web/popup.html", "w").write("<!doctype html><meta charset=utf-8><title>Opener</title><p>MARK12END</p><script>setTimeout(()=>window.open('plain.html','small','width=500,height=400'),1500)</script>")
lines = "".join(f"<p>line {n} of a long made-up page <a href=#>link</a></p>" for n in range(6000))
open(f"{p}/web/busy.html", "w").write(f"<!doctype html><meta charset=utf-8><title>Busy</title><p id=x>0</p>{lines}<script>let n=0;setInterval(()=>{{x.textContent=++n;let e=document.createElement('p');e.textContent='new '+n;x.after(e);scrollTo(0,(n*40)%60000)}},100)</script>")
page("one.html", "Garden plan", "garden"); page("two.html", "Travel plan", "travel")
MAKE
( cd "$p/web" && exec /usr/bin/python3 -I -m http.server 8931 --bind 127.0.0.1 ) > /dev/null 2>&1 & web=$!
one=http://127.0.0.1:8931/one.html; two=http://127.0.0.1:8931/two.html
curl -fsSL --max-time 400 -o "$p/browser.dmg" "https://download.mozilla.org/?product=firefox-latest-ssl&os=osx&lang=en-US" || { echo "DOWNLOAD failed"; exit 31; }
/usr/bin/hdiutil attach -quiet -nobrowse -readonly -mountpoint "$p/mount" "$p/browser.dmg" && cp -R "$p/mount/Firefox.app" "$p/apps/"
/usr/bin/hdiutil detach -quiet "$p/mount"
fox="$p/apps/Firefox.app"
/usr/bin/defaults read "$fox/Contents/Info" CFBundleShortVersionString >> "$results" || exit 32
cat > "$p/profile/user.js" <<'PREFS'
user_pref("browser.aboutwelcome.enabled", false);
user_pref("browser.shell.checkDefaultBrowser", false);
user_pref("datareporting.policy.dataSubmissionEnabled", false);
user_pref("termsofuse.bypassNotification", true);
user_pref("startup.homepage_welcome_url", "");
user_pref("dom.disable_open_during_load", false);
user_pref("browser.startup.homepage_override.mstone", "ignore");
PREFS
begin() { /usr/bin/open -n -a "$fox" --args -profile "$p/profile" "$@"; sleep 15; }
end() { /usr/bin/pkill -x firefox; sleep 5; }
go() { /usr/bin/open -a "$fox" "$1"; sleep 6; }
shot() { /usr/sbin/screencapture -x "$p/$1.png" 2>/dev/null && c "picture:$1" "$p/$1.png"; }
more() { "$fox/Contents/MacOS/firefox" -profile "$p/profile" "$@" > /dev/null 2>&1 & }
spent() { ps -Axww -o time=,rss=,command= | /usr/bin/python3 -I -c '
import sys
cpu = mem = 0
for l in sys.stdin:
    t, m, c = l.split(None, 2)
    if "/Firefox.app/Contents/" in c and "python" not in c.lower():
        a = t.split(":"); cpu += float(a[-1]) + 60 * int(a[-2]) + (3600 * int(a[-3]) if len(a) > 2 else 0); mem += int(m)
print(f"{sys.argv[2]}: {cpu:.1f} s processor time, {mem // 1024} MB")' "$fox" "$1" >> "$results"; }
get() {
  mkdir -p "$p/mount" "$p/apps/$1"
  curl -fsSL --max-time 200 -o "$p/$1.dmg" "https://download.mozilla.org/?product=firefox-latest-ssl&os=osx&lang=$1" || return 1
  /usr/bin/hdiutil attach -quiet -nobrowse -readonly -mountpoint "$p/mount" "$p/$1.dmg" && cp -R "$p/mount/Firefox.app" "$p/apps/$1/"
  /usr/bin/hdiutil detach -quiet "$p/mount"; rm -f "$p/$1.dmg"
}
always() { echo 'user_pref("browser.privatebrowsing.autostart", true);' >> "$p/profile/user.js"; }
usual() { sed -i '' '/autostart/d' "$p/profile/user.js"; echo 'user_pref("browser.privatebrowsing.autostart", false);' >> "$p/profile/user.js"; }
base="$fox"
look() {
  usual; begin "$one"; w "$1 usual, nobody asked" menu; w "$1 usual" role; sleep 3; w "$1 usual" menu; w "$1 usual" parts; w "$1 usual" recall
  more --private-window "$one"; sleep 6; w "$1 second window" menu; w "$1 second window" parts; w "$1 second window" recall; end
  always; begin "$one"; w "$1 always" role; sleep 3; w "$1 always" menu; w "$1 always" parts; w "$1 always" recall; shot "always$2"; end; usual
}
look now 1
mkdir -p "$p/apps/ext" && cp -R "$fox" "$p/apps/ext/" && fox="$p/apps/ext/Firefox.app" && mkdir -p "$fox/Contents/Resources/distribution"
cat > "$fox/Contents/Resources/distribution/policies.json" <<'POLICY'
{"policies":{"DisplayBookmarksToolbar":"always","Bookmarks":[{"Title":"Example","URL":"http://127.0.0.1:8931/two.html","Placement":"toolbar"}],"ExtensionSettings":{"uBlock0@raymondhill.net":{"installation_mode":"force_installed","private_browsing":true,"default_area":"navbar","install_url":"https://addons.mozilla.org/firefox/downloads/latest/ublock-origin/latest.xpi"}}}}
POLICY
begin "$one"; sleep 20; w "extension" role; sleep 3; w "extension" parts; w "extension" recall
more --private-window "$one"; sleep 6; w "extension, second window" parts; w "extension, second window" recall; shot ext; end
echo 'user_pref("sidebar.revamp", true); user_pref("sidebar.verticalTabs", true);' >> "$p/profile/user.js"
begin "$one"; w "vertical" role; sleep 3; w "vertical" parts
more --private-window "$one"; sleep 6; w "vertical, second window" parts; w "vertical, second window" recall; shot vertical; end
sed -i '' '/verticalTabs/d' "$p/profile/user.js"; echo 'user_pref("sidebar.verticalTabs", false);' >> "$p/profile/user.js"
fox="$base"
for round in 1 2; do
  begin "http://127.0.0.1:8931/busy.html"; sleep 5; spent "$round busy page, not asked, start"; sleep 25; spent "$round busy page, not asked, 25 s later"
  end; begin "http://127.0.0.1:8931/busy.html"; w "busy page" role; sleep 5; spent "$round busy page, asked, start"; sleep 25; spent "$round busy page, asked, 25 s later"
  end; begin "$one"; sleep 5; spent "$round quiet page, not asked, start"; sleep 15; spent "$round quiet page, not asked, 15 s later"
  w "quiet page" role; sleep 5; spent "$round quiet page, asked, start"; sleep 15; spent "$round quiet page, asked, 15 s later"; end
done
mkdir -p "$p/apps/esr"
if curl -fsSL --max-time 200 -o "$p/esr.dmg" "https://download.mozilla.org/?product=firefox-esr-latest-ssl&os=osx&lang=en-US"; then
  /usr/bin/hdiutil attach -quiet -nobrowse -readonly -mountpoint "$p/mount" "$p/esr.dmg" && cp -R "$p/mount/Firefox.app" "$p/apps/esr/"; /usr/bin/hdiutil detach -quiet "$p/mount"
  fox="$p/apps/esr/Firefox.app"; /usr/bin/defaults read "$fox/Contents/Info" CFBundleShortVersionString >> "$results"
  rm -rf "$p/profile2"; mkdir "$p/profile2"; cp "$p/profile/user.js" "$p/profile2/"; mv "$p/profile" "$p/profile1"; mv "$p/profile2" "$p/profile"
  look esr 2
fi
fox="$base"; kill $web
echo "CHECK_EXIT=$rc" >> "$results"
( cd "$p" && tar -czf results.tgz results.txt $(ls | grep 'png$') 2>/dev/null )
/usr/bin/openssl smime -encrypt -binary -aes256 -outform DER -in "$p/results.tgz" -out "$out/results.der" "$p/cert.pem" || exit 33
echo "CHECK_EXIT=$rc"
