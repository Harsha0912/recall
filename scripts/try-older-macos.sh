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
begin first
echo "== FIRST LAUNCH"; child; sleep 15; alive; "$p/ui" windows; "$p/ui" tree "$pid" | head -30; shot 1-first; show "$d/data"
echo "== CLOSE THE WINDOW"; "$p/ui" close "$pid"; sleep 6; "$p/ui" shot "$pid" "$shots/2-menu.png"
echo "== START RECORDING"; "$p/ui" pick "$pid" "Finish Setup…"; sleep 2; env $vars "$recall" resume 2>&1 | head -3; sleep 3; lines started; shot 3-started
echo "== SCREEN TEXT"; for w in marigold juniper; do printf "The purple %s lantern waits by the harbor.\n" "$w" > "$p/$w.txt"; open -a TextEdit "$p/$w.txt"; sleep 15; done; lines text; shot 4-text
find_it marigold; find_it zebra
echo "== SEARCH WINDOW"; "$p/ui" pick "$pid" "Search Recall…"; sleep 4; "$p/ui" type "$pid" "purple juniper"; sleep 5; "$p/ui" tree "$pid" | head -40; shot 5-search
echo "== SETTINGS"; "$p/ui" pick "$pid" "Settings…"; sleep 4; "$p/ui" tree "$pid" | head -60; shot 6-settings; alive
echo "== SPEECH"; env $vars "$recall" call-mode on 2>&1 | head -2; sleep 4
say -o "$p/v.aiff" "The orange compass is ready for the meeting tomorrow morning. Please bring the blue folder and the train tickets."; afplay "$p/v.aiff"; sleep 5; afplay "$p/v.aiff"
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16; do sleep 15; [ $((i % 4)) = 0 ] && lines "speech $((i*15))s"; done; find_it compass
echo "== STATUS COMMAND"; limit 60 env $vars "$recall" status 2>&1 | head -60 | cut -c1-220
echo "== PAUSE AND RESUME"; env $vars "$recall" pause; sleep 6; "$p/ui" shot "$pid" "$shots/7-paused.png"; env $vars "$recall" resume; sleep 6; lines resumed
echo "== QUIT AND OPEN AGAIN"; stop; child; sleep 15; alive; lines reopened; find_it marigold; shot 8-reopened; stop
echo "== CRASH REPORTS"; ls "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | grep -i recall || echo none
for f in "$HOME/Library/Logs/DiagnosticReports"/*ecall*; do [ -f "$f" ] && cp "$f" "$out/"; done
kill "$(pgrep -x TextEdit)" 2>/dev/null
echo "== DONE"
exit 0
