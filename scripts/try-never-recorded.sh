#!/bin/bash
set -u -o pipefail
app="$1"; out="$2"; r="$app/Contents/MacOS/recall"; mkdir -p "$out"
p=$(mktemp -d "${TMPDIR:-/tmp}/never.XXXXXX"); d="$p/data"; mkdir -p "$d" "$p/models" "$p/frames"
export RECALL_DATA_DIR="$d" RECALL_MODELS_DIR="$p/models" RECALL_KEYCHAIN_SERVICE="never.$$" RECALL_VIDEO_SEGMENT_SECONDS=30
echo "MACOS $(sw_vers -productVersion) CPUS $(sysctl -n hw.ncpu) HEAD $(git rev-parse HEAD~1) SCREEN $(system_profiler SPDisplaysDataType 2>/dev/null | grep -m1 Resolution | xargs)"
cat > "$p/sw.swift" <<'SWIFT'
import AppKit
import ApplicationServices
import Vision
import AVFoundation

setvbuf(stdout, nil, _IOLBF, 0)
let a = CommandLine.arguments
func say(_ t: String) { print(t) }
func attribute(_ e: AXUIElement, _ n: String) -> AnyObject? {
    var v: AnyObject?
    return AXUIElementCopyAttributeValue(e, n as CFString, &v) == .success ? v : nil
}
func element(_ e: AXUIElement, _ n: String) -> AXUIElement? {
    guard let v = attribute(e, n), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    return unsafeBitCast(v, to: AXUIElement.self)
}
func kids(_ e: AXUIElement, _ n: String = "AXChildren") -> [AXUIElement] { attribute(e, n) as? [AXUIElement] ?? [] }
func words(_ e: AXUIElement) -> [String] {
    ["AXTitle", "AXDescription", "AXValue"].compactMap { attribute(e, $0) as? String }.filter { !$0.isEmpty }
}
func role(_ e: AXUIElement) -> String { attribute(e, "AXRole") as? String ?? "?" }
func all(_ root: AXUIElement) -> [AXUIElement] {
    var found: [AXUIElement] = []
    func walk(_ e: AXUIElement, _ d: Int) { found.append(e); if d < 30 { kids(e).forEach { walk($0, d + 1) } } }
    walk(root, 0)
    return found
}
func frame(_ e: AXUIElement) -> CGRect? {
    guard let p = attribute(e, "AXPosition"), let s = attribute(e, "AXSize") else { return nil }
    var point = CGPoint.zero, size = CGSize.zero
    AXValueGetValue(p as! AXValue, .cgPoint, &point); AXValueGetValue(s as! AXValue, .cgSize, &size)
    return CGRect(origin: point, size: size)
}
func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
@discardableResult func wait(_ limit: Double, _ done: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(limit)
    while Date() < end { if done() { return true }; spin(0.1) }
    return done()
}
func press(_ e: AXUIElement) { DispatchQueue.global().async { AXUIElementPerformAction(e, "AXPress" as CFString) }; spin(0.6) }
func click(_ r: CGRect) {
    for t in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: CGPoint(x: r.midX, y: r.midY), mouseButton: .left)?.post(tap: .cghidEventTap); spin(0.06)
    }
}
func key(_ code: CGKeyCode, _ flags: CGEventFlags) {
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down); e?.flags = flags; e?.post(tap: .cghidEventTap); spin(0.06)
    }
}
if a[1] == "read" {
    guard let image = NSImage(contentsOfFile: a[2])?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { say("READ no picture"); exit(0) }
    let ask = VNRecognizeTextRequest(); ask.recognitionLevel = .accurate; ask.usesLanguageCorrection = false
    try? VNImageRequestHandler(cgImage: image).perform([ask])
    let text = (ask.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ").lowercased()
    let clean = text.filter { $0.isLetter }
    say("READ \(image.width)x\(image.height) " + a.dropFirst(3).map { "\($0)=\(clean.contains($0.lowercased()))" }.joined(separator: " "))
    exit(0)
}
if a[1] == "note" {
    let app = NSApplication.shared; app.setActivationPolicy(.regular)
    let w = NSWindow(contentRect: NSRect(x: 80, y: 260, width: 900, height: 360), styleMask: [.titled], backing: .buffered, defer: false)
    let t = NSTextView(frame: w.contentView!.bounds); t.string = a[2]; t.font = .systemFont(ofSize: 64, weight: .bold)
    w.title = "Test note"; w.contentView = t; w.makeKeyAndOrderFront(nil); app.activate(ignoringOtherApps: true)
    DispatchQueue.main.asyncAfter(deadline: .now() + (Double(a[3]) ?? 10)) { exit(0) }
    app.run()
}
if a[1] == "tick" {
    let app = NSApplication.shared; app.setActivationPolicy(.regular)
    let w = NSWindow(contentRect: NSRect(x: Double(a[3])!, y: Double(a[4])!, width: 560, height: 150), styleMask: [.titled], backing: .buffered, defer: false)
    let t = NSTextView(frame: w.contentView!.bounds); t.font = .monospacedSystemFont(ofSize: 34, weight: .bold)
    w.title = a[2]; w.contentView = t; w.makeKeyAndOrderFront(nil)
    func show() { t.string = "\(a[2]) \(Int(Date().timeIntervalSince1970))" }
    show(); Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in show() }
    signal(SIGUSR1, SIG_IGN)
    var sound: NSSound?
    let play = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
    play.setEventHandler { sound = NSSound(contentsOfFile: (try? String(contentsOfFile: a[5], encoding: .utf8)) ?? "", byReference: true); say("PLAY \(a[2]) \(sound?.play() ?? false) \(Date().timeIntervalSince1970)") }
    play.resume(); app.run()
}
if a[1] == "scan" {
    for path in a.dropFirst(2) {
        guard let image = NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
        let ask = VNRecognizeTextRequest(); ask.recognitionLevel = .accurate; ask.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: image).perform([ask])
        let lines = (ask.results ?? []).compactMap { $0.topCandidates(1).first?.string }.filter { $0.lowercased().contains("tick") }
        say("SCAN \((path as NSString).lastPathComponent) \(image.width)x\(image.height) \(lines.joined(separator: " | ").prefix(300))")
    }
    exit(0)
}
if a[1] == "front" {
    say("FRONT \(NSRunningApplication(processIdentifier: pid_t(a[2])!)?.activate(options: [.activateAllWindows]) ?? false)"); spin(0.5); exit(0)
}
if a[1] == "trust" {
    say("AX \(AXIsProcessTrusted()) SCREEN \(CGPreflightScreenCaptureAccess()) MIC \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)"); exit(0)
}
func now() -> String { String(format: "%.3f", Date().timeIntervalSince1970) }
let pid = pid_t(a[1])!, what = a[2]
let recall = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(recall, 5)
func window() -> AXUIElement? { kids(recall, "AXWindows").first { (frame($0)?.height ?? 0) > 60 } }
func outline() -> AXUIElement? { window().flatMap { w in all(w).first { role($0) == "AXOutline" } } }
func bar() -> AXUIElement? { element(recall, "AXExtrasMenuBar").flatMap { kids($0).first } }
func openSettings() -> Bool {
    if outline() != nil { return true }
    guard wait(20, { bar() != nil }), let bar = bar() else { say("no menu bar item"); return false }
    guard let item = all(bar).first(where: { words($0).contains { $0.hasPrefix("Settings") } }) else { say("no Settings in the menu"); return false }
    press(item)
    return wait(8) { outline() != nil }
}
func page(_ name: String) -> Bool {
    guard openSettings(), let list = outline() else { say("settings did not open"); return false }
    func row() -> AXUIElement? { (outline().map { kids($0, "AXRows") } ?? []).first { all($0).contains { words($0).contains(name) } } }
    guard !kids(list, "AXRows").isEmpty, row() != nil else { say("no page \(name)"); return false }
    for n in 1...5 {
        guard let f = row().flatMap(frame) else { spin(0.5); continue }
        click(f); spin(0.9)
        if let now = row(), attribute(now, "AXSelected") as? Bool ?? true { return true }
        say("page \(name) not selected, try \(n)"); spin(0.5)
    }
    say("no page \(name)"); return false
}
func label(_ e: AXUIElement) -> String {
    words(e).first { $0 != "0" && $0 != "1" } ?? element(e, "AXTitleUIElement").flatMap { words($0).first } ?? (attribute(e, "AXHelp") as? String ?? "")
}
func value(_ e: AXUIElement) -> String {
    guard let v = attribute(e, "AXValue") else { return "-" }
    if let n = v as? NSNumber { return n.intValue == 1 ? "on" : "off" }
    return v as? String ?? "?"
}
let kinds: Set<String> = ["AXCheckBox", "AXSwitch", "AXPopUpButton", "AXRadioButton", "AXButton", "AXMenuButton"]
func controls() -> [AXUIElement] {
    guard let w = window(), let list = outline() else { return [] }
    let side = Set(all(list).map { CFHash($0) })
    return all(w).filter { kinds.contains(role($0)) && !side.contains(CFHash($0)) }
}
func pick(_ name: String) -> AXUIElement? {
    let c = controls()
    return c.first { label($0) == name } ?? c.first { label($0).hasPrefix(name) }
}
func enabled(_ e: AXUIElement) -> Bool { attribute(e, "AXEnabled") as? Bool != false }
switch what {
case "page":
    guard page(a[3]), let w = window() else { exit(1) }
    for c in controls() { say("  \(a[3]) | \(role(c).dropFirst(2)) | \(label(c)) | \(value(c))\(enabled(c) ? "" : " | greyed out")") }
    let text = all(w).filter { role($0) == "AXStaticText" }.compactMap { words($0).first }
    say("  \(a[3]) | words | \(text.joined(separator: " / ").prefix(1800))")
    if a.count > 4, let f = frame(w) {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-R\(Int(f.minX)),\(Int(f.minY)),\(Int(f.width)),\(Int(f.height))", a[4]]
        try? p.run(); p.waitUntilExit()
    }
case "set":
    guard page(a[3]), let c = pick(a[4]) else { say("SET \(a[4]) missing"); exit(1) }
    let before = value(c)
    guard enabled(c) else { say("SET \(a[4]) greyed out, is \(before)"); exit(2) }
    if before != a[5] { press(c); wait(4) { pick(a[4]).map(value) == a[5] } }
    say("SET \(a[4]) from \(before) to \(pick(a[4]).map(value) ?? "gone")")
    let extra = kids(recall, "AXWindows").dropFirst().flatMap { all($0).flatMap(words) } + (window().map { kids($0, "AXSheets") } ?? []).flatMap { all($0).flatMap(words) }
    if !extra.isEmpty { say("SET also showed: \(extra.joined(separator: " / ").prefix(500))") }
case "get":
    guard page(a[3]), let c = pick(a[4]) else { say("GET \(a[4]) missing"); exit(1) }
    say("GET \(a[4]) is \(value(c))\(enabled(c) ? "" : ", greyed out")")
case "choose":
    guard page(a[3]), let c = pick(a[4]) else { say("CHOOSE \(a[4]) missing"); exit(1) }
    let before = value(c); press(c)
    guard wait(4, { all(c).contains { role($0) == "AXMenuItem" && words($0).contains(a[5]) } }), let item = all(c).first(where: { role($0) == "AXMenuItem" && words($0).contains(a[5]) }) else { say("CHOOSE \(a[5]) not offered"); key(53, []); exit(1) }
    press(item); spin(0.6); say("CHOOSE \(a[4]) from \(before) to \(pick(a[4]).map(value) ?? "gone")")
case "press":
    guard page(a[3]), let c = pick(a[4]) else { say("PRESS \(a[4]) missing"); exit(1) }
    press(c); spin(1); say("PRESS \(a[4]) front \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none")")
case "shortcut":
    guard page("Shortcuts"), let c = pick("Change Quick Search shortcut") else { say("SHORTCUT row missing"); exit(1) }
    if a[3] == "Clear" || a[3] == "Reset" {
        guard let b = pick(a[3]) else { say("SHORTCUT no \(a[3])"); exit(1) }
        press(b)
    } else { press(c); key(40, [.maskControl, .maskAlternate]); spin(0.6) }
    say("SHORTCUT now \(pick("Change Quick Search shortcut").flatMap { attribute($0, "AXValue") as? String } ?? "-")")
case "try":
    if window() != nil { for _ in 0..<3 where window() != nil { key(13, .maskCommand); wait(1.5) { window() == nil } } }
    NSWorkspace.shared.runningApplications.first { $0.localizedName == "Finder" }?.activate(); spin(1)
    a[3] == "old" ? key(3, .maskAlternate) : key(40, [.maskControl, .maskAlternate])
    say("TRY \(a[3]) keys opened search \(wait(3) { window() != nil })")
    if window() != nil { key(53, []); spin(0.5) }
case "close":
    for _ in 0..<3 {
        guard let w = window() else { break }
        if let b = element(w, "AXCloseButton") { press(b) } else {
            NSRunningApplication(processIdentifier: pid)?.activate(); spin(0.5); key(13, .maskCommand)
        }
        wait(2) { window() == nil }
    }
    say("CLOSED \(window() == nil)")
case "windows":
    say("WINDOWS " + kids(recall, "AXWindows").map { "[\(label($0))] " + all($0).filter { role($0) == "AXStaticText" || kinds.contains(role($0)) }.compactMap { let t = label($0); return t.isEmpty ? nil : kinds.contains(role($0)) ? "<\(t) \(value($0))>" : t }.joined(separator: " / ").prefix(1500) }.joined(separator: " || "))
case "button":
    let hits = kids(recall, "AXWindows").flatMap(all).filter { role($0) == "AXButton" && words($0).contains(a[3]) }
    say("BUTTON \(a[3]) found \(hits.count) at \(now())"); if let hit = hits.first { press(hit) }
case "addapp":
    guard page("Never Recorded"), let c = pick("Add App") else { say("ADD menu missing"); controls().forEach { say("  has \(role($0)) \(label($0))") }; exit(1) }
    press(c)
    guard wait(5, { all(recall).contains { role($0) == "AXMenuItem" && words($0).contains(a[3]) } }), let item = all(recall).first(where: { role($0) == "AXMenuItem" && words($0).contains(a[3]) }) else { say("ADD \(a[3]) not offered"); key(53, []); exit(1) }
    say("CLICK \(now()) app"); AXUIElementPerformAction(item, "AXPress" as CFString); say("CLICKED \(now())")
    say("LISTED \(wait(5) { controls().contains { label($0).contains("Remove") } }) \(now())")
case "addsite":
    guard page("Never Recorded"), let w = window(), let f = all(w).first(where: { attribute($0, "AXIdentifier") as? String == "recall.settings.never.site" }), let r = frame(f) else { say("ADD site field missing"); exit(1) }
    click(r); AXUIElementSetAttributeValue(f, "AXValue" as CFString, a[3] as CFString); spin(0.5)
    guard let b = pick("Add website") ?? controls().first(where: { label($0) == "Add" }) else { say("ADD button missing"); exit(1) }
    say("ADD enabled \(enabled(b)) field \(value(f))"); say("CLICK \(now()) site"); AXUIElementPerformAction(b, "AXPress" as CFString); say("CLICKED \(now())"); spin(1)
    say("LISTED \(controls().map(label).filter { $0.contains("Remove") }) \(now())")
case "remove":
    guard page("Never Recorded"), let c = controls().first(where: { label($0).contains("Remove") && label($0).contains(a[3]) }) else { say("REMOVE \(a[3]) missing"); exit(1) }
    press(c); spin(1)
    guard let ok = kids(recall, "AXWindows").flatMap(all).first(where: { role($0) == "AXButton" && words($0).contains("Record Again") }) else { say("REMOVE no question"); exit(1) }
    say("REMOVE asked: \(kids(recall, "AXWindows").flatMap(all).filter { role($0) == "AXStaticText" }.flatMap(words).filter { $0.contains("again") || $0.contains("From now") || $0.contains("still leaves") })")
    say("AGAIN \(now())"); press(ok); spin(1); say("LISTED \(controls().map(label).filter { $0.contains("Remove") })")
case "tab":
    guard page(a[3]) else { exit(1) }
    NSRunningApplication(processIdentifier: pid)?.activate(); spin(0.5)
    var path: [String] = []
    for _ in 0..<Int(a[4])! {
        key(48, []); spin(0.12)
        let e = element(recall, "AXFocusedUIElement")
        path.append(e.map { "\(role($0).dropFirst(2)):\(label($0).prefix(28))" } ?? "none")
    }
    say("TAB \(a[3]) different \(Set(path).count) list \(path.contains { $0.hasPrefix("Outline") }) search \(path.contains { $0.hasPrefix("TextField") && $0.contains("Search") || $0.hasPrefix("SearchField") })")
    say("  " + path.joined(separator: " > ").prefix(1500))
default: say("unknown \(what)"); exit(1)
}
SWIFT
swiftc -swift-version 5 "$p/sw.swift" -o "$p/sw" 2>&1 | grep error:
[ -x "$p/sw" ] || { echo "NO DRIVER"; exit 24; }
"$p/sw" trust
make() {
  c="$p/$1.app/Contents"; mkdir -p "$c/MacOS"; cp "$p/sw" "$c/MacOS/tick"
  printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>%s</string><key>CFBundleName</key><string>%s</string><key>CFBundleExecutable</key><string>tick</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>' "$2" "$1" > "$c/Info.plist"
  codesign -s - -f "$p/$1.app" 2>/dev/null; /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister "$p/$1.app"
}
make "Alpha Note" com.example.alphanote; make "Beta Note" com.example.betanote
now() { perl -MTime::HiRes=time -e 'printf "%.2f", time'; }
lim() { perl -e 'alarm shift; exec @ARGV' "$@"; }
start() { "$app/Contents/MacOS/RecallApp" > "$p/app.log" 2>&1 & pid=$!; sleep 10; kill -0 $pid 2>/dev/null || { echo "NOT RUNNING"; tail -5 "$p/app.log"; }; }
stop() { "$p/sw" $pid close > /dev/null; lim 20 "$r" quit --app-only > /dev/null 2>&1; for n in $(seq 1 60); do kill -0 $pid 2>/dev/null || break; sleep 0.25; done; kill -0 $pid 2>/dev/null && { echo "still running after 15 s, killed"; kill -9 $pid; }; wait $pid 2>/dev/null; }
s() { "$p/sw" $pid "$@" 2>&1; }
front() { "$p/sw" front "$1" > /dev/null; }
state() { echo "STATE $1: $(cat "$d/control.json" 2>/dev/null | tr -d ' \n' | cut -c1-300)"; python3 - "$d/app-status.json" <<'P'
import json,sys
try: x=json.load(open(sys.argv[1]))
except Exception as e: print("  no status",e); sys.exit()
print("  ",x.get("state"),x.get("message"))
for l in x.get("sources") or []: print("    ",l[:230])
P
}
asked() { screencapture -x "$out/$1.png"; }
play() { printf %s "$2" > "$p/$1.play"; kill -USR1 "$3"; }
echo "== SETUP $(now)"
start; s button "Start recording"; sleep 3; s button "Done"; sleep 2; asked setup
"$r" call-mode on | head -1
for n in alpha beta; do : > "$p/$n.play"; done
opened() { open -n --stdout "$p/$1.log" --stderr "$p/$1.log" "$p/$2.app" --args tick "$3" 10 "$4" "$p/$1.play"; sleep 3; pgrep -f "$2.app/Contents/MacOS/tick" | head -1; }
alpha=$(opened alpha "Alpha Note" alphatick 560); beta=$(opened beta "Beta Note" betatick 390); echo "OPENED alpha $alpha beta $beta"
words() { say -o "$p/$1.aiff" "$2"; }
words violin "The copper violin is hidden in the green meadow today."
words ladder "The orange ladder leans against the wooden barn today."
words anchor "The silver anchor was left beside the quiet harbor today."
words teapot "The yellow teapot stands under the old bridge today."
words candle "The purple candle burns behind the kitchen window today."
words fountain "The marble fountain froze during the long winter night."
heard() { echo "HEARD $1"; lim 60 "$r" transcript list --since 30m 2>/dev/null | cut -c1-120 | sed 's/^/    /'; }
for i in $(seq 1 24); do sleep 15; line=$(python3 -c "import json;print([l for l in json.load(open('$d/app-status.json')).get('sources') or [] if l.startswith('Transcription')])" 2>/dev/null); echo "$line" | grep -qiE "download|prepar|loading|wait" || break; done; echo "SPEECH after $((i*15)) s: ${line:0:200}"
state ready
echo "== QUIT, NOTHING LISTED $(now)"
front $beta; sleep 3; play beta "$p/violin.aiff" $beta; sleep 14; stop; start; sleep 45; state "after quit, nothing listed"; heard "violin expected"
echo "== LISTED WHILE RUNNING $(now)"
s addapp "Alpha Note" | tee "$p/app.txt"; grep -q "^LISTED true" "$p/app.txt" || { echo "THE APP WAS NOT ADDED, STOPPING"; stop; exit 25; }; s close; front $alpha
play alpha "$p/ladder.aiff" $alpha; sleep 15; play beta "$p/anchor.aiff" $beta; sleep 60; state "listed"; heard "anchor expected, ladder not"
echo "== QUIT, LISTED $(now)"
play beta "$p/teapot.aiff" $beta; sleep 14; stop; start; sleep 5; play beta "$p/candle.aiff" $beta; sleep 60; state "listed, after quit"; heard "teapot and candle expected"
echo "== STARTED BY THE SAME SCRIPT $(now)"
kill $alpha $beta; sleep 2; : > "$p/alpha.play"; : > "$p/beta.play"
"$p/Alpha Note.app/Contents/MacOS/tick" tick alphatick 10 560 "$p/alpha.play" > "$p/alpha2.log" 2>&1 & alpha=$!
"$p/Beta Note.app/Contents/MacOS/tick" tick betatick 10 390 "$p/beta.play" > "$p/beta2.log" 2>&1 & beta=$!
sleep 12; play beta "$p/fountain.aiff" $beta; sleep 60; state "same script"; heard "fountain expected if macOS keeps them apart"
kill $alpha $beta; cat "$p/alpha.log" "$p/beta.log" "$p/alpha2.log" "$p/beta2.log"; stop
ls "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | grep -i recall || echo "no crash reports"
echo "== DONE $(now)"
exit 0
