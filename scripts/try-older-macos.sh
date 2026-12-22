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
allow() {
  for db in "$HOME/Library/Application Support/com.apple.TCC/TCC.db" "/Library/Application Support/com.apple.TCC/TCC.db"; do
    for service in "$@"; do
      sudo sqlite3 "$db" "CREATE TEMP TABLE t AS SELECT * FROM access WHERE client='/bin/bash' LIMIT 1; UPDATE t SET service='$service', client='io.github.harsha0912.recall', client_type=0, csreq=NULL, auth_value=2; INSERT OR REPLACE INTO access SELECT * FROM t; SELECT 'GIVEN', service FROM t;" 2>&1 | head -3
    done
  done
  sudo pkill -x tccd; sleep 3
}
need() { [ -e "$1" ] || { echo "STOPPED: missing $1"; exit 4; }; }
front() { echo "  FRONT $(lsappinfo info -only name "$(lsappinfo front)" | cut -d= -f2)"; "$p/ui" windows | grep -vE "Wallpaper|Desktop|Dock|Menubar|Backstop" | head -6; }
see() { sleep "$1"; shot "$2"; front; }
fopen() { osascript -e "tell application \"Finder\" to open (POSIX file \"$1\" as alias)" 2>&1 | grep -i error; }
echo "== 1 THE DISK IMAGE"; mkdir "$p/disk"; ditto "$app" "$p/disk/Recall.app"; ln -s /Applications "$p/disk/Applications"
python3 -c "
import sys;sys.path.insert(0,'scripts');import disk_image as d
open('$p/disk/'+d.SETTINGS,'wb').write(d.finder_settings('Recall 1.0.0'))"
xcrun swift scripts/make-install-picture.swift "$p/disk/.background.tiff" 2>&1 | head -3
hdiutil create -quiet -volname "Recall 1.0.0" -srcfolder "$p/disk" -fs HFS+ -format UDZO "$HOME/Downloads/Recall.dmg"; ls -l "$HOME/Downloads/Recall.dmg" | cut -c1-60
osascript -e 'tell application "Finder" to activate'; fopen "$HOME/Downloads/Recall.dmg"; see 8 01-disk; [ -d "/Volumes/Recall 1.0.0/Recall.app" ] || { echo "NOT MOUNTED BY FINDER, trying open"; open "$HOME/Downloads/Recall.dmg"; see 8 01-disk; }; need "/Volumes/Recall 1.0.0/Recall.app"
echo "== 2 OPENED FROM THE DISK INSTEAD OF COPIED"; for v in DATA_DIR:data MODELS_DIR:models; do launchctl setenv "RECALL_${v%%:*}" "$p/first/${v##*:}"; done; launchctl setenv RECALL_KEYCHAIN_SERVICE "oldermac.first.$$"
fopen "/Volumes/Recall 1.0.0/Recall.app"; see 8 02-from-disk; pid=$(pgrep -nx RecallApp); [ -n "$pid" ] && "$p/ui" tree "$pid" | head -12 && "$p/ui" press "$pid" "Close This Copy"; sleep 3; pkill -x RecallApp
echo "== 3 COPIED TO APPLICATIONS"; s=$(date +%s); osascript -e 'with timeout of 120 seconds' -e 'tell application "Finder" to duplicate (POSIX file "/Volumes/Recall 1.0.0/Recall.app" as alias) to (POSIX file "/Applications" as alias)' -e 'end timeout' 2>&1 | cut -c1-120; echo "  COPY_SECONDS $(($(date +%s)-s))"; hdiutil detach -quiet "/Volumes/Recall 1.0.0"; need /Applications/Recall.app
app=/Applications/Recall.app; recall="$app/Contents/MacOS/recall"; d="$p/first"; vars="RECALL_DATA_DIR=$d/data RECALL_MODELS_DIR=$d/models RECALL_KEYCHAIN_SERVICE=oldermac.first.$$"
osascript -e 'tell application "Finder" to activate' -e 'tell application "Finder" to open (POSIX file "/Applications" as alias)' >/dev/null 2>&1; sleep 2
echo "== 4 FIRST OPEN"; fopen "$app"; see 8 03-welcome; pid=$(pgrep -nx RecallApp); echo "  PID $pid"; asked welcome; [ -n "$pid" ] || { echo "STOPPED: Recall is not running"; exit 4; }
echo "== 5 ALLOW ACCESSIBILITY"; "$p/ui" press "$pid" "Accessibility: Allow…"; see 8 04-accessibility; "$p/ui" tree "$pid" | grep -v "Welcome to Recall" | tail -14
echo "== 6 ALLOW SCREEN RECORDING"; "$p/ui" press "$pid" "Screen & System Audio Recording: Allow…"; see 8 05-screen; "$p/ui" tree "$pid" | tail -14
echo "== 7 ALLOW THE MICROPHONE"; "$p/ui" press "$pid" "Microphone: Allow…"; see 6 06-microphone
echo "== 8 PERMISSIONS GIVEN BY THE SCRIPT, THEN QUIT AND OPENED AGAIN"; osascript -e 'tell application "System Settings" to quit' 2>&1 | head -1; stop; pkill -x UserNotificationCenter; allow kTCCServiceAccessibility kTCCServiceScreenCapture kTCCServiceMicrophone; fopen "$app"; see 10 07-again; pid=$(pgrep -nx RecallApp); show "$d/data" | head -3; "$p/ui" tree "$pid" | head -16
echo "== 9 START RECORDING"; "$p/ui" press "$pid" "Start recording"; see 6 08-started; "$p/ui" press "$pid" "Done"; see 3 09-done; "$p/ui" shot "$pid" "$shots/10-menu.png"
echo "== 10 FIRST NOTE AND FIRST SEARCH"; echo "The purple harbor lantern is number 4417." > "$p/note.txt"; open -a TextEdit "$p/note.txt"; s=$(date +%s); sleep 6
osascript -e 'tell application "System Events" to key code 3 using option down' 2>&1 | head -1; see 3 11-option-f; "$p/ui" type "$pid" "purple harbor"
for i in 1 2 3 4 5 6 7 8 9 10; do "$p/ui" tree "$pid" | grep -q "4417" && { echo "  FOUND $(($(date +%s)-s)) s after the note opened"; break; }; sleep 3; done; see 1 12-found; "$p/ui" tree "$pid" | grep -E "StaticText|TextEdit" | head -12
"$p/ui" press "$pid" "Open moment"; see 6 13-moment; show "$d/data"; kill "$pid"
for v in RECALL_DATA_DIR RECALL_MODELS_DIR RECALL_KEYCHAIN_SERVICE; do launchctl unsetenv $v; done
echo "== CRASH REPORTS"; ls "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | grep -i recall || echo none
echo "== DONE"
exit 0
