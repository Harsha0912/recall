#!/bin/bash
set -u -o pipefail
app="$1/Recall.app"; out="$2"; recall="$app/Contents/MacOS/recall"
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
allow() {
  for db in "$HOME/Library/Application Support/com.apple.TCC/TCC.db" "/Library/Application Support/com.apple.TCC/TCC.db"; do
    sudo sqlite3 "$db" "CREATE TEMP TABLE t AS SELECT * FROM access WHERE client='/bin/bash' AND service IN ($1); UPDATE t SET client='io.github.harsha0912.recall', client_type=0, csreq=NULL, auth_value=2; INSERT OR REPLACE INTO access SELECT * FROM t; SELECT 'GIVEN', service FROM t;" 2>&1 | head -5
  done
  sudo pkill -x tccd; sleep 3
}
begin first
echo "== RECORD, THEN QUIT AND OPEN AGAIN"; child; sleep 10; "$p/ui" press "$pid" "Start recording"; sleep 4; shot 0-done; "$p/ui" press "$pid" "Done"; texts; texts; lines before | grep "Visual record"; stop; child; sleep 12; alive; asked reopened
echo "== PICTURE IN A MOMENT"; seek "purple marigold"; "$p/ui" press "$pid" "Open moment"
for i in 1 2 3 4 5 6; do sleep 5; "$p/ui" tree "$pid" | grep -q "Checking for a preview" || break; done; echo "  WAITED $((i*5)) s"; "$p/ui" tree "$pid" | sed -n 18,45p; shot 1-moment
echo "== TIMELINE"; seek "purple marigold"; "$p/ui" press "$pid" "Show in Timeline"
for i in 1 2 3 4 5 6; do sleep 5; "$p/ui" tree "$pid" | grep -q "Looking for saved frames" || break; done; echo "  WAITED $((i*5)) s"; "$p/ui" tree "$pid" | sed -n 18,45p; shot 2-timeline
"$p/ui" press "$pid" "Play selected moments"; sleep 4; shot 3-played; asked timeline; stop
echo "== OPENED FROM FINDER, TextEdit was open"; osascript -e 'tell application "Finder" to activate' -e "tell application \"Finder\" to open (POSIX file \"$1\" as alias)" 2>&1 | head -2; sleep 3
launchctl setenv RECALL_DATA_DIR "$p/finder"; launchctl setenv RECALL_MODELS_DIR "$p/findermodels"; launchctl setenv RECALL_KEYCHAIN_SERVICE "oldermac.finder.$$"
osascript -e "tell application \"Finder\" to open (POSIX file \"$app\" as alias)" 2>&1 | head -2; sleep 12; pid=$(pgrep -nx RecallApp); echo "  PID $pid"
lsappinfo info -only name "$(lsappinfo front)"; "$p/ui" windows; shot 4-finder; open "$1"; sleep 3; osascript -e 'tell application "Finder" to activate'; sleep 1; osascript -e "tell application \"Finder\" to open (POSIX file \"$app\" as alias)" >/dev/null 2>&1; sleep 4; echo "  OPENED A SECOND TIME"; "$p/ui" windows | head -5; shot 5-finder-again; [ -n "$pid" ] && kill "$pid"
for v in RECALL_DATA_DIR RECALL_MODELS_DIR RECALL_KEYCHAIN_SERVICE; do launchctl unsetenv $v; done
echo "== CRASH REPORTS"; ls "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | grep -i recall || echo none
echo "== DONE"
exit 0
