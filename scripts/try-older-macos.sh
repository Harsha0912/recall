#!/bin/bash
set -u -o pipefail
app="$1/after/Recall.app"; out="$2"; recall="$app/Contents/MacOS/recall"
p=$(mktemp -d "${TMPDIR:-/tmp}/oldermac.XXXXXX"); mkdir -p "$out"; shots="$out"
echo "MACOS $(sw_vers -productVersion) $(sw_vers -buildVersion) CPUS $(sysctl -n hw.ncpu) MEM_GB $(($(sysctl -n hw.memsize)/1073741824)) FREE_GB $(df -g / | awk 'NR==2{print $4}')"
csrutil status
vtool -show-build "$app/Contents/MacOS/RecallApp" | grep -E "minos|sdk"
codesign --verify --deep --strict "$app" && echo "SIGNATURE ok"
cat > "$p/ui.swift" <<'S'
import AppKit
import ApplicationServices
import AVFoundation
let a = CommandLine.arguments
func attr(_ e: AXUIElement, _ n: String) -> CFTypeRef? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, n as CFString, &v) == .success ? v : nil }
func str(_ e: AXUIElement, _ n: String) -> String { (attr(e, n) as? String) ?? "" }
func all(_ root: AXUIElement) -> [AXUIElement] {
    var q = (attr(root, "AXWindows") as? [AXUIElement]) ?? [], i = 0
    while i < q.count, i < 1500 { q += (attr(q[i], "AXChildren") as? [AXUIElement]) ?? []; i += 1 }
    return q
}
func say(_ e: AXUIElement) -> String { ["AXRole", "AXTitle", "AXDescription", "AXValue"].map { str(e, $0) }.filter { !$0.isEmpty }.joined(separator: "~") }
switch a[1] {
case "trust":
    print("AX", AXIsProcessTrusted(), "SCREEN", CGPreflightScreenCaptureAccess(), "MIC", AVCaptureDevice.authorizationStatus(for: .audio).rawValue)
case "type":
    let fields = all(AXUIElementCreateApplication(Int32(a[2])!)).filter { ["AXTextField", "AXSearchField"].contains(str($0, "AXRole")) }
    print("FIELDS", fields.count, fields.first.map { AXUIElementSetAttributeValue($0, "AXValue" as CFString, a[3] as CFString).rawValue } ?? -99)
case "menu":
    let app = AXUIElementCreateApplication(Int32(a[2])!)
    AXUIElementSetMessagingTimeout(app, 1)
    guard let bar = attr(app, "AXExtrasMenuBar"), let item = (attr(bar as! AXUIElement, "AXChildren") as? [AXUIElement])?.first else { print("NOMENU"); break }
    AXUIElementSetMessagingTimeout(item, 1)
    _ = AXUIElementPerformAction(item, "AXPress" as CFString); usleep(700_000)
    let menus = (attr(item, "AXChildren") as? [AXUIElement]) ?? []
    for m in menus { print("  MENU", ((attr(m, "AXChildren") as? [AXUIElement]) ?? []).prefix(6).map { str($0, "AXTitle") }.filter { !$0.isEmpty }); _ = AXUIElementPerformAction(m, "AXCancel" as CFString) }
case "tree":
    for e in all(AXUIElementCreateApplication(Int32(a[2])!)) { let s = say(e); if s.contains("~") { print("  ", s.prefix(170)) } }
case "press":
    let hits = all(AXUIElementCreateApplication(Int32(a[2])!)).filter { str($0, "AXRole") == "AXButton" && (str($0, "AXTitle") == a[3] || str($0, "AXDescription") == a[3]) }
    print("PRESS", a[3], hits.count, hits.first.map { AXUIElementPerformAction($0, "AXPress" as CFString).rawValue } ?? -99)
case "close":
    let window = ((attr(AXUIElementCreateApplication(Int32(a[2])!), "AXWindows") as? [AXUIElement]) ?? []).first
    let button = window.flatMap { attr($0, "AXCloseButton") }
    print("CLOSE", window.map { str($0, "AXTitle") } ?? "no window", button.map { AXUIElementPerformAction($0 as! AXUIElement, "AXPress" as CFString).rawValue } ?? -99)
case "shot", "pick":
    let app = AXUIElementCreateApplication(Int32(a[2])!)
    guard let bar = attr(app, "AXExtrasMenuBar"), let item = (attr(bar as! AXUIElement, "AXChildren") as? [AXUIElement])?.first else { print("NOMENU"); break }
    AXUIElementSetMessagingTimeout(item, 1)
    _ = AXUIElementPerformAction(item, "AXPress" as CFString); usleep(900_000)
    guard let menu = (attr(item, "AXChildren") as? [AXUIElement])?.first else { print("NO OPEN MENU"); break }
    let lines = (attr(menu, "AXChildren") as? [AXUIElement]) ?? []
    print("  MENU", lines.map { str($0, "AXTitle") }.filter { !$0.isEmpty }.prefix(9))
    if a[1] == "shot" {
        var point = CGPoint.zero, size = CGSize.zero
        if let v = attr(menu, "AXPosition") { AXValueGetValue(v as! AXValue, .cgPoint, &point) }
        if let v = attr(menu, "AXSize") { AXValueGetValue(v as! AXValue, .cgSize, &size) }
        let task = Process(); task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-R", "\(Int(point.x) - 6),\(Int(point.y) - 4),\(Int(size.width) + 12),\(Int(size.height) + 8)", a[3]]
        try? task.run(); task.waitUntilExit()
        _ = AXUIElementPerformAction(menu, "AXCancel" as CFString)
    } else if let hit = lines.first(where: { str($0, "AXTitle") == a[3] }) {
        print("PICK", a[3], AXUIElementPerformAction(hit, "AXPress" as CFString).rawValue)
    } else { print("PICK none"); _ = AXUIElementPerformAction(menu, "AXCancel" as CFString) }
case "windows":
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in list where (w["kCGWindowLayer"] as? Int ?? 0) < 25 { print("  WIN", w["kCGWindowOwnerName"] ?? "?", w["kCGWindowName"] ?? "", w["kCGWindowLayer"] ?? 0) }
default: break
}
S
swiftc -O "$p/ui.swift" -o "$p/ui" 2>&1 | grep error
"$p/ui" trust
show() { python3 - "$1" <<'P'
import json,sys
try: s=json.load(open(sys.argv[1]+"/app-status.json"))
except Exception as e: print("  STATUS none",e); sys.exit()
print("  STATUS",{k:s.get(k) for k in("pid","state","message","accessibilityTrusted","screenRecording","microphone","menuBarItemShown","loginItem")})
for l in s.get("sources") or []: print("    ",l[:220])
P
}
models() { du -sm "$1/models" "$HOME/Library/Application Support/FluidAudio" 2>/dev/null | sed 's/^/  DISK_MB /'; }
prompts() { "$p/ui" windows; pgrep -fl 'universalAccessAuthWarn|UserNotificationCenter' | sed 's/^/  PROMPTPROC /'; }
begin() { d="$p/$1"; mkdir -p "$d/data" "$d/models"; vars="RECALL_DATA_DIR=$d/data RECALL_MODELS_DIR=$d/models RECALL_KEYCHAIN_SERVICE=oldermac.$1.$$"; }
own() { open -n --env RECALL_DATA_DIR="$d/data" --env RECALL_MODELS_DIR="$d/models" --env RECALL_KEYCHAIN_SERVICE="oldermac.$1.$$" "$app"; sleep 1; pid=$(pgrep -nx RecallApp); echo "  PID $pid"; }
limit() { perl -e 'alarm shift; exec @ARGV' "$@"; }
child() { env $vars "$app/Contents/MacOS/RecallApp" > "$d/app.log" 2>&1 & pid=$!; echo "  PID $pid"; }
stop() { limit 20 env $vars "$recall" quit 2>&1 | head -3 | sed 's/^/  QUIT /'; for i in 1 2 3 4 5 6 7 8 9 10 11 12; do kill -0 "$pid" 2>/dev/null || break; sleep 1; done; kill -0 "$pid" 2>/dev/null && { echo "  STILL RUNNING, terminating"; kill "$pid"; sleep 2; }; }

shot() { screencapture -x "$shots/$1.png" 2>&1 | head -2; }
lines() { python3 - "$d/data/app-status.json" "$1" <<'L'
import json,sys
try: s=json.load(open(sys.argv[1]))
except Exception as e: print("  STATUS none",e); sys.exit()
print("  "+sys.argv[2],s.get("state"),s.get("message"))
for l in s.get("sources") or []: print("     ",l[:260])
L
}
find_it() { echo "  SEARCH $1: $(limit 40 env $vars "$recall" search "$1" 2>&1 | head -6 | tr '\n' '|' | cut -c1-400)"; }
alive() { kill -0 "$pid" 2>/dev/null && echo "  RUNNING" || { echo "  NOT RUNNING"; tail -20 "$d/app.log"; }; }
asked() { if "$p/ui" windows | grep -q "SecurityAgent"; then echo "STOPPED: macOS is asking for a password at: $1"; shot asked; kill "$pid" 2>/dev/null; exit 3; fi; }
seek() {
  "$p/ui" pick "$pid" "Search Recall…" | tail -1; sleep 3; "$p/ui" type "$pid" "$1"; sleep 5; asked "search $1"
  "$p/ui" tree "$pid" | grep -E "Keywords|Meaning|No results|No match|Nothing" | head -5 | sed "s/^/  RESULT $1:/"
}
texts() { for w in marigold juniper; do printf "The purple %s lantern waits by the harbor.\n" "$w" > "$p/$w.txt"; open -a TextEdit "$p/$w.txt"; sleep 10; done; }
see() { "$p/ui" pick "$pid" "Search Recall…" >/dev/null; sleep 2; "$p/ui" type "$pid" "$1" >/dev/null; sleep 4; asked "search $1"; "$p/ui" tree "$pid" | grep -E "Keywords|Meaning" | grep -i "$2"; }
cat > "$p/server.py" <<'SERVER'
import http.server, sys, threading, time, urllib.request, urllib.error
folder, port = sys.argv[1], int(sys.argv[2]); lock = threading.Lock(); free = [0.0]
def mode(): return open(folder + "/mode").read().split()
def pace(n):
    rate = float(mode()[1]) * 1e6
    if rate <= 0: return
    with lock:
        at = max(free[0], time.time()); free[0] = at + n / rate
    time.sleep(max(0, at - time.time()))
class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def do_HEAD(self): self.go(False)
    def do_GET(self): self.go(True)
    def drop(self, *what):
        print(int(time.time()), *what, self.path[-60:], flush=True); self.close_connection = True; self.connection.close()
    def go(self, body):
        if mode()[0] == "down": return self.drop("REFUSED")
        r = urllib.request.Request("https://huggingface.co" + self.path, method=self.command)
        if self.headers.get("Range"): r.add_header("Range", self.headers["Range"])
        try: up = urllib.request.urlopen(r, timeout=30)
        except urllib.error.HTTPError as e: up = e
        self.send_response(up.status)
        for k in ("Content-Length", "Content-Range", "Content-Type", "ETag", "Accept-Ranges", "Link"):
            if up.headers.get(k): self.send_header(k, up.headers[k])
        if not up.headers.get("Content-Length"): self.send_header("Connection", "close"); self.close_connection = True
        self.end_headers(); n = 0; size = int(up.headers.get("Content-Length") or 0); big = size > 5e6
        if big: print(int(time.time()), up.status, "range", self.headers.get("Range"), size, self.path[-60:], flush=True)
        while body:
            b = up.read(65536)
            if not b: break
            if mode()[0] == "down": return self.drop("CUT after", n)
            pace(len(b)); self.wfile.write(b); n += len(b)
        if big: print(int(time.time()), "DONE", n, self.path[-50:], flush=True)
    def log_message(self, *a): pass
class S(http.server.ThreadingHTTPServer):
    daemon_threads = True
    def handle_error(self, *a): pass
S(("127.0.0.1", port), H).serve_forever()
SERVER
echo "== FIRST START WITHOUT INTERNET $(date +%s)"; begin offline
wall='(version 1)(allow default)(deny network-outbound (remote ip))'
sandbox-exec -p "$wall" curl -sS -m 5 -o /dev/null https://huggingface.co; echo "  CONTROL curl exit $? (must not be 0)"
env $vars sandbox-exec -p "$wall" "$app/Contents/MacOS/RecallApp" > "$d/app.log" 2>&1 & pid=$!; sleep 10; alive
"$p/ui" press "$pid" "Start recording"; sleep 3; shot offline-1; "$p/ui" press "$pid" "Done"; env $vars "$recall" call-mode on | head -1; sleep 4
printf 'copper violin meadow 8821\n' > "$d/sample.txt"; open -a TextEdit "$d/sample.txt"
say -o "$d/v.aiff" "This is the silver anchor part of the meeting. We talk about the silver anchor and then we stop."; afplay "$d/v.aiff"
sleep 40; lines offline; "$p/ui" menu "$pid"; echo "  TEXT $(see "copper violin" 8821 | head -1)"; "$p/ui" tree "$pid" | grep StaticText | head -6; shot offline-2
echo "  SPOKEN offline: $(see "silver anchor" "silver anchor part" | head -1)"; "$p/ui" pick "$pid" "Settings…" | tail -1; sleep 3; stop
echo "== THE SAME, WITH INTERNET AGAIN, nobody speaks $(date +%s)"; child; for i in 1 2 3 4; do sleep 25; lines "online $((i*25))s" | grep -E "Transcription|Meaning|Audio"; done; echo "  SPOKEN online: $(see "silver anchor" "silver anchor part" | head -1)"; shot offline-3; stop
mv "$HOME/Library/Application Support/FluidAudio" "$p/models-from-offline" 2>/dev/null
begin slow; echo "up 1.5" > "$d/mode"; python3 "$p/server.py" "$d" 8931 > "$d/server.log" 2>&1 & server=$!
export REGISTRY_URL=http://127.0.0.1:8931; ls "$HOME/Library/Application Support/FluidAudio" 2>&1 | head -2
sleep 1; curl -s -m 10 -o /dev/null -w '  SERVER_CHECK %{http_code}\n' http://127.0.0.1:8931/api/models/FluidInference/parakeet-tdt-0.6b-v2-coreml
child; sleep 10; "$p/ui" press "$pid" "Start recording"; sleep 2; "$p/ui" press "$pid" "Done"
texts() { for n in 1 2 3; do echo "$1 marigold $n $RANDOM" > "$d/$1$n.txt"; open -a TextEdit "$d/$1$n.txt"; sleep 12; done; }
line() { python3 -c "
import json;s=json.load(open('$d/data/app-status.json'))
print('  $1',s['state'],[l[:260] for l in s.get('sources') or [] if l.startswith(('Screen text','Audio','Transcription','Visual record'))])"; du -sk "$HOME/Library/Application Support/FluidAudio" 2>/dev/null | cut -f1 | sed 's/^/    MODEL_KB /'; }
env $vars "$recall" call-mode on; sleep 3
words="apple banana carrot donkey elephant feather guitar hammer"
n=0; for w in $words; do n=$((n+1)); say -o "$d/$w.aiff" "This is the $w part of the meeting. We talk about the $w for a little while and then we stop."; done
say -o "$d/island.aiff" "This is the island part of the meeting. We talk about the island for a little while and then we stop."
found() { o=""; for w in $words island; do see "$w" "the $w part" >/dev/null && o="$o $w"; done; echo "  $1 $(date +%s) FOUND:$o"; }
echo "== SLOW DOWNLOAD"; echo "== EIGHT PARTS while the download runs at 1.5 MB/s $(date +%s)"; for w in $words; do afplay "$d/$w.aiff"; sleep 5; done; line spoke; found spoke
echo "== QUIT during the download $(date +%s)"; stop; grep -c DONE "$d/server.log"; tail -2 "$d/server.log" | cut -c1-150
echo "up 0" > "$d/mode"
echo "== OPENED AGAIN, fast line, nobody speaks $(date +%s)"; child; for i in 1 2 3 4 5 6; do sleep 20; line "quiet $((i*20))s"; done; found quiet; "$p/ui" menu "$pid"
echo "== ONE NEW PART $(date +%s)"; afplay "$d/island.aiff"; for i in 1 2; do sleep 30; line "spoke $i"; found "spoke $i"; done
echo "== SERVER"; cut -c1-150 "$d/server.log" | head -60
kill "$(pgrep -x TextEdit)" 2>/dev/null; stop; kill $server
echo "== CRASH REPORTS"; ls "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | grep -i recall || echo none
echo "== DONE"
exit 0
