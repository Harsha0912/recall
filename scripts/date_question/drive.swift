import AppKit
import ApplicationServices

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments
let app = arguments[1], folder = arguments[2], service = arguments[3], models = arguments[4], pictures = arguments[5], label = arguments[6]
let mode = arguments[7], part = mode
func environmentSize() -> (Int, Int)? {
    let p = (ProcessInfo.processInfo.environment["TOUR_SIZE"] ?? "").split(separator: "x").compactMap { Int($0) }
    return p.count == 2 ? (p[0], p[1]) : nil
}
func say(_ text: String) { print("FOCUS \(label) \(text)") }
func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}
func element(_ e: AXUIElement, _ name: String) -> AXUIElement? {
    guard let v = attribute(e, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    return unsafeBitCast(v, to: AXUIElement.self)
}
func kids(_ e: AXUIElement, _ name: String = "AXChildren") -> [AXUIElement] { attribute(e, name) as? [AXUIElement] ?? [] }
func words(_ e: AXUIElement) -> [String] {
    ["AXTitle", "AXDescription", "AXValue"].compactMap { attribute(e, $0) as? String }.filter { !$0.isEmpty }
}
func role(_ e: AXUIElement) -> String { attribute(e, "AXRole") as? String ?? "?" }
func find(_ root: AXUIElement, depth: Int = 0, _ yes: (AXUIElement) -> Bool) -> AXUIElement? {
    if yes(root) { return root }
    guard depth < 25 else { return nil }
    for kid in kids(root) { if let hit = find(kid, depth: depth + 1, yes) { return hit } }
    return nil
}
func frame(_ e: AXUIElement) -> CGRect? {
    guard let p = attribute(e, "AXPosition"), let s = attribute(e, "AXSize") else { return nil }
    var point = CGPoint.zero, size = CGSize.zero
    AXValueGetValue(p as! AXValue, .cgPoint, &point); AXValueGetValue(s as! AXValue, .cgSize, &size)
    return CGRect(origin: point, size: size)
}
func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
@discardableResult func wait(_ limit: Double, _ done: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(limit)
    while Date() < end { if done() { return true }; spin(0.05) }
    return done()
}
func click(_ point: CGPoint) {
    for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        spin(0.06)
    }
}
func center(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }
func key(_ code: CGKeyCode, _ flags: CGEventFlags) {
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
        event?.flags = flags; event?.post(tap: .cghidEventTap); spin(0.05)
    }
}
func tool(_ path: String, _ args: [String]) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
    try? p.run(); p.waitUntilExit()
}
var process = Process()
process.executableURL = URL(fileURLWithPath: app + "/Contents/MacOS/RecallApp")
var environment = ProcessInfo.processInfo.environment
environment["RECALL_DATA_DIR"] = folder; environment["RECALL_KEYCHAIN_SERVICE"] = service
environment["RECALL_MODELS_DIR"] = models; environment["RECALL_TEST_HOOKS"] = "1"
process.environment = environment
process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
func frontName() -> String { NSWorkspace.shared.frontmostApplication?.localizedName ?? "none" }
func other() {
    tool("/usr/bin/open", ["-e", folder + "/../note.txt"])
    wait(10) { frontName() == "TextEdit" }; spin(0.8)
}
if let size = environmentSize() {
    let all = CGDisplayCopyAllDisplayModes(CGMainDisplayID(), [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary) as? [CGDisplayMode] ?? []
    if let m = all.filter({ $0.width == size.0 && $0.height == size.1 }).max(by: { $0.pixelWidth < $1.pixelWidth }) { CGDisplaySetDisplayMode(CGMainDisplayID(), m, nil); spin(3) }
}
say("screen \(NSScreen.screens.first?.frame ?? .zero) room \(NSScreen.screens.first?.visibleFrame ?? .zero)")
say("front at start \(frontName())")

if false { tool("/usr/bin/defaults", ["write", "-g", "AppleInterfaceStyle", "-string", "Dark"]) }
say("system style \(UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleInterfaceStyle"] ?? "light")")
var recall = AXUIElementCreateSystemWide()
AXUIElementSetMessagingTimeout(recall, 5)
var aim: String?
func window() -> AXUIElement? {
    let all = kids(recall, "AXWindows").filter { (frame($0)?.height ?? 0) > 60 }
    if let aim { return all.first { words($0).contains(aim) } }
    return all.first
}
var shots = 0
func shoot(_ name: String) {
    guard let w = window(), let r = frame(w) else { return say("\(name) no window for picture") }
    shots += 1
    tool("/usr/sbin/screencapture", ["-x", "-R\(Int(r.minX) - 10),\(Int(r.minY) - 10),\(Int(r.width) + 20),\(Int(r.height) + 20)", "\(pictures)/\(label)-\(name).png"])
}
func describe(_ e: AXUIElement?) -> String { e.map { "\(role($0)):\(words($0).first ?? "-")" } ?? "nothing" }
func sample(_ name: String) {
    let w = element(recall, "AXFocusedWindow")
    let list = window().flatMap { find($0) { role($0) == "AXOutline" } }
    say("\(name) front=\(frontName()) active=\(attribute(recall, "AXFrontmost") as? Bool ?? false) keyWindow=\(describe(w)) focused=\(describe(element(recall, "AXFocusedUIElement"))) list=\(list == nil ? "no" : "yes") listFocused=\(list.flatMap { attribute($0, "AXFocused") as? Bool } ?? false)")
}
func menuBarItem() -> AXUIElement? { element(recall, "AXExtrasMenuBar").flatMap { kids($0).first } }
func menuItem(_ title: String) -> AXUIElement? {
    guard let menu = menuBarItem().flatMap({ kids($0).first }) else { return nil }
    return kids(menu).first { words($0).contains { $0.hasPrefix(title) } }
}
func press(_ title: String) -> Bool {
    guard let item = menuItem(title) else { say("menu item \(title) missing"); return false }
    AXUIElementPerformAction(item, "AXPress" as CFString); return true
}
func clickMenu(_ title: String) -> Bool {
    guard let bar = menuBarItem(), let place = frame(bar) else { say("menu bar item missing"); return false }
    click(center(place))
    var row: CGRect?
    func look() -> Bool { row = menuItem(title).flatMap(frame); return (row?.width ?? 0) > 0 && (row?.minY ?? 0) > 5 }
    var how = "mouse"
    if !wait(2, look) {
        how = "press"
        tool("/usr/sbin/screencapture", ["-x", "\(pictures)/\(label)-menu-click-failed.png"])
        DispatchQueue.global().async { AXUIElementPerformAction(bar, "AXPress" as CFString) }
        _ = wait(3, look)
    }
    guard let row, row.width > 0, row.minY > 5 else { say("menu row \(title) missing, bar \(place) row \(String(describing: row))"); key(53, []); return false }
    say("menu opened by \(how), row \(row)")
    spin(0.3); click(center(row)); return true
}
func settingsShown() -> Bool { window().flatMap { find($0) { role($0) == "AXOutline" } } != nil }
func close() {
    for _ in 0..<3 where window() != nil { key(13, .maskCommand); wait(1.5) { window() == nil } }
    if window() != nil { say("window did not close") }
    spin(0.4)
}
func inner() -> CGRect {
    guard let s = NSScreen.screens.first else { return .zero }
    return CGRect(x: s.visibleFrame.minX, y: s.frame.height - s.visibleFrame.maxY, width: s.visibleFrame.width, height: s.visibleFrame.height)
}
let controls: Set<String> = ["AXButton", "AXCheckBox", "AXPopUpButton", "AXTextField", "AXSlider", "AXRadioButton", "AXMenuButton", "AXSwitch", "AXSearchField", "AXDisclosureTriangle", "AXLink"]
func isTitleBar(_ e: AXUIElement) -> Bool { ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"].contains(attribute(e, "AXSubrole") as? String ?? "") }
func named(_ e: AXUIElement) -> String {
    let own = words(e).first ?? (attribute(e, "AXHelp") as? String).flatMap { $0.isEmpty ? nil : "help:" + $0 }
    let title = element(e, "AXTitleUIElement").flatMap { words($0).first }
    return own ?? title ?? ""
}
func short(_ e: AXUIElement) -> String { "\(role(e).dropFirst(2)):\(named(e).prefix(38))" }
func everyControl(_ root: AXUIElement) -> [AXUIElement] {
    var found: [AXUIElement] = []
    func walk(_ e: AXUIElement, _ depth: Int) {
        if controls.contains(role(e)), !isTitleBar(e) { found.append(e) }
        guard depth < 30 else { return }
        for k in kids(e) { walk(k, depth + 1) }
    }
    walk(root, 0); return found
}
func audit(_ name: String) {
    guard let w = window(), let r = frame(w) else { return say("AUDIT \(name) no window") }
    let v = inner()
    var unnamed: [String] = [], outside: [String] = [], small: [String] = [], nodes = 0
    func walk(_ e: AXUIElement, _ depth: Int, _ scrolls: Bool) {
        nodes += 1
        let kind = role(e), f = frame(e) ?? .zero
        let isControl = controls.contains(kind) && !isTitleBar(e)
        if isControl, named(e).isEmpty || (words(e).isEmpty && kind != "AXTextField" && element(e, "AXTitleUIElement") == nil) { unnamed.append("\(short(e)) \(Int(f.minX - r.minX)),\(Int(f.minY - r.minY)) \(Int(f.width))x\(Int(f.height))") }
        if kind == "AXImage", named(e).isEmpty { unnamed.append("Image \(Int(f.minX - r.minX)),\(Int(f.minY - r.minY)) \(Int(f.width))x\(Int(f.height))") }
        if !scrolls, depth > 0, f.width > 1, f.height > 1, !r.insetBy(dx: -2, dy: -2).contains(f) { outside.append("\(short(e)) \(Int(f.minX - r.minX)),\(Int(f.minY - r.minY)) \(Int(f.width))x\(Int(f.height))") }
        if isControl, f.width > 0, min(f.width, f.height) < 16 { small.append("\(short(e)) \(Int(f.width))x\(Int(f.height))") }
        guard depth < 30 else { return }
        let inside = scrolls || kind == "AXScrollArea"
        for k in kids(e) { walk(k, depth + 1, inside) }
    }
    walk(w, 0, false)
    say("AUDIT \(name) window \(Int(r.width))x\(Int(r.height)) at \(Int(r.minX)),\(Int(r.minY)) room \(Int(v.width))x\(Int(v.height)) fits \(v.insetBy(dx: -1, dy: -1).contains(r)) nodes \(nodes) unnamed \(unnamed.count) \(unnamed.prefix(12)) outside \(outside.count) \(outside.prefix(8)) small \(small.count) \(small.prefix(8))")
}
func drag(_ from: CGPoint, _ to: CGPoint) {
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: from, mouseButton: .left)?.post(tap: .cghidEventTap); spin(0.1)
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: from, mouseButton: .left)?.post(tap: .cghidEventTap); spin(0.1)
    for step in 1...8 {
        let part = CGFloat(step) / 8
        let point = CGPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part)
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap); spin(0.03)
    }
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: to, mouseButton: .left)?.post(tap: .cghidEventTap); spin(0.4)
}
func place() -> CGRect { window().flatMap(frame) ?? .zero }
var good = 0, bad = 0
func check(_ id: String, _ what: String, _ ok: Bool, _ detail: String = "") {
    if ok { good += 1 } else { bad += 1; shoot("BAD-\(id)") ; if window() == nil { tool("/usr/sbin/screencapture", ["-x", "\(pictures)/\(label)-BAD-\(id).png"]) } }
    say("BTN \(ok ? "ok " : "BAD") \(id) \(what)\(detail.isEmpty ? "" : " | " + detail.prefix(260))")
}
func skip(_ id: String, _ why: String) { say("BTN n/a \(id) \(why)") }
func byID(_ id: String) -> AXUIElement? { window().flatMap { find($0) { attribute($0, "AXIdentifier") as? String == id } } }
func byName(_ start: String, _ kinds: Set<String> = ["AXButton", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXLink", "AXDisclosureTriangle"]) -> AXUIElement? {
    window().flatMap { find($0) { kinds.contains(role($0)) && words($0).contains { $0.hasPrefix(start) } } }
}
func text(_ part: String) -> Bool { window().flatMap { find($0) { words($0).contains { $0.contains(part) } } } != nil }
func value(_ e: AXUIElement?) -> String { e.flatMap { attribute($0, "AXValue").map { "\($0)" } } ?? "none" }
func lab(_ e: AXUIElement?) -> String { e.flatMap { words($0).first } ?? "none" }
func enabled(_ e: AXUIElement?) -> Bool { e.flatMap { attribute($0, "AXEnabled") as? Bool } ?? false }
func hit(_ e: AXUIElement?) -> Bool {
    guard let e, let f = frame(e), f.width > 0, f.height > 0 else { return false }
    click(center(f)); spin(0.35); return true
}
func rightClick(_ p: CGPoint) {
    for t in [CGEventType.mouseMoved, .rightMouseDown, .rightMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: t == .mouseMoved ? .left : .right)?.post(tap: .cghidEventTap); spin(0.08)
    }
}
func shown(_ title: String) -> AXUIElement? {
    find(recall) { role($0) == "AXMenuItem" && words($0).contains { $0.hasPrefix(title) } && (frame($0)?.height ?? 0) > 5 && (frame($0)?.minY ?? 0) > 5 && (frame($0)?.width ?? 0) > 20 }
}
func choose(_ opener: AXUIElement?, _ path: [String]) -> Bool {
    guard let opener, let f = frame(opener) else { return false }
    click(center(f)); spin(0.5)
    for (i, title) in path.enumerated() {
        var item: AXUIElement?
        guard wait(2.5, { item = shown(title); return item != nil }), let item, let place = frame(item) else {
            say("menu choice \(title) not shown"); key(53, []); spin(0.2); key(53, []); spin(0.2); return false
        }
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: center(place), mouseButton: .left)?.post(tap: .cghidEventTap); spin(0.4)
        if i == path.count - 1 { click(center(place)); spin(0.5) }
    }
    return true
}
func pasteboard() -> String { NSPasteboard.general.string(forType: .string) ?? "" }
func clearPasteboard() { NSPasteboard.general.clearContents(); NSPasteboard.general.setString("EMPTY", forType: .string) }
func fresh() -> Bool {
    for _ in 0..<4 where window() != nil { key(13, .maskCommand); wait(0.8) { window() == nil } }
    other(); key(3, .maskAlternate)
    if !wait(4, { window() != nil }) { _ = press("Search Recall"); wait(5) { window() != nil } }
    _ = wait(5) { byID("recall.search.row.0") != nil || text("No moments yet") }
    spin(0.4); return window() != nil
}
func type(_ codes: [CGKeyCode]) { for c in codes { key(c, []) } }
func query() -> String { value(byID("recall.search.query")) }
func row(_ i: Int) -> AXUIElement? { byID("recall.search.row.\(i)") }
func rowCount() -> Int { (0..<400).firstIndex { row($0) == nil } ?? 400 }
func detail() -> Bool { byID("recall.search.detail.timeline") != nil || byID("recall.search.detail.next") != nil }
func timeline() -> Bool { byID("recall.search.timeline.back") != nil }
func settings() -> Bool { settingsShown() }
let field = "recall.search.query"
let kas: [CGKeyCode] = [40, 0, 1]
func relaunch() -> Bool {
    if process.isRunning { process.terminate(); process.waitUntilExit() }
    process = Process()
    process.executableURL = URL(fileURLWithPath: app + "/Contents/MacOS/RecallApp")
    process.environment = environment
    process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return false }
    recall = AXUIElementCreateApplication(process.processIdentifier)
    AXUIElementSetMessagingTimeout(recall, 5)
    let up = wait(40) { menuBarItem() != nil }; spin(6); return up
}
func fullMenu() -> [String] {
    guard let menu = menuBarItem().flatMap({ kids($0).first }) else { return [] }
    return kids(menu).flatMap { item -> [String] in
        let t = words(item).first ?? "—"
        let on = (attribute(item, "AXEnabled") as? Bool) == false ? " (off)" : ""
        return [t + on] + kids(item).flatMap { kids($0) }.map { "   > " + (words($0).first ?? "—") + ((attribute($0, "AXEnabled") as? Bool) == false ? " (off)" : "") }
    }
}
func notices() {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in list {
        guard let owner = w["kCGWindowOwnerName"] as? String, let pid = w["kCGWindowOwnerPID"] as? Int32,
            ["UserNotificationCenter", "universalAccessAuthWarn", "SecurityAgent"].contains(owner)
        else { continue }
        let front = kids(AXUIElementCreateApplication(pid), "AXWindows").first
        let found = front.map { everyControl($0) } ?? []
        say("macOS asks: \(owner) \(found.map(short))")
        tool("/usr/sbin/screencapture", ["-x", "\(pictures)/\(label)-macos-asks.png"])
        guard owner != "SecurityAgent" else { continue }
        for title in ["Allow", "OK", "Deny", "Don\u{2019}t Allow", "Cancel"] {
            if let button = found.first(where: { words($0).contains(title) }) {
                say("pressed \(title): \(AXUIElementPerformAction(button, "AXPress" as CFString).rawValue)"); spin(1); break
            }
        }
    }
}
func refreshMenu() {
    notices()
    guard let bar = menuBarItem(), let place = frame(bar) else { return }
    click(center(place)); spin(0.7); key(53, []); spin(0.4)
}
func menuSays(_ start: String) -> Bool { refreshMenu(); return fullMenu().contains { $0.contains(start) } }
func deep(_ start: String) -> Bool {
    refreshMenu()
    guard let bar = menuBarItem(), let item = find(bar, { role($0) == "AXMenuItem" && words($0).contains { $0.hasPrefix(start) } && kids($0).isEmpty }) else { say("no menu item \(start)"); return false }
    DispatchQueue.global().async { AXUIElementPerformAction(item, "AXPress" as CFString) }
    spin(0.6); return true
}
func openRows() -> Bool { guard fresh(), row(0) != nil else { return false }; return true }

let files = FileManager.default
func lines() -> [String] {
    var found: [String] = []
    func walk(_ e: AXUIElement, _ depth: Int) {
        if role(e) == "AXStaticText", let t = words(e).first, !found.contains(t) { found.append(t) }
        guard depth < 30 else { return }
        for k in kids(e) { walk(k, depth + 1) }
    }
    if let w = window() { walk(w, 0) }
    return found
}
func buttons() -> [String] { window().map { everyControl($0).map(short) } ?? [] }
func read(_ name: String) {
    say("READ \(name) \(lines().map { String($0.prefix(260)) }.joined(separator: " | ").prefix(3200))"); say("CONTROLS \(name) \(buttons().prefix(40))"); shoot(name)
}
func page() -> String {
    guard let list = window().flatMap({ find($0) { role($0) == "AXOutline" } }), let row = kids(list, "AXSelectedRows").first else { return "none" }
    return find(row) { role($0) == "AXStaticText" && !words($0).isEmpty }.flatMap { words($0).first } ?? "unnamed"
}
func top() -> String { refreshMenu(); return fullMenu().prefix(5).joined(separator: " ; ") }
func menuShot(_ name: String) {
    guard let bar = menuBarItem(), let at = frame(bar) else { return }
    click(center(at)); spin(0.9); tool("/usr/sbin/screencapture", ["-x", "\(pictures)/\(label)-\(name).png"]); key(53, []); spin(0.4)
}
func reveal(_ e: AXUIElement?) -> AXUIElement? {
    guard let e else { return nil }
    AXUIElementPerformAction(e, "AXScrollToVisible" as CFString); spin(0.6); return e
}
@discardableResult func run(_ path: String, _ args: [String]) -> String {
    let p = Process(), pipe = Pipe(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args; p.environment = environment
    p.standardOutput = pipe; p.standardError = pipe; guard (try? p.run()) != nil else { return "did not start" }
    let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
    return out.trimmingCharacters(in: .whitespacesAndNewlines)
}
func cli(_ args: String...) { say("CLI \(args) \(run(app + "/Contents/MacOS/recall", args).prefix(200))") }
func maker(_ args: String...) { say("MAKER \(run(environment["MAKER"] ?? "", [args[0], folder] + args.dropFirst()).prefix(200))") }
func setMode(_ path: String, _ bits: Int) { do { try files.setAttributes([.posixPermissions: bits], ofItemAtPath: path) } catch { say("mode \(bits) failed \(error)") } }
func stop() { if process.isRunning { process.terminate(); process.waitUntilExit() } }
func start(_ settle: Double = 6) { check("start", "Recall starts", relaunch()); spin(max(0, settle - 6)) }
func done() -> Never { stop(); say("END good \(good) bad \(bad)"); exit(0) }
func chooseSettings(_ title: String) -> Bool {
    guard let r = window().flatMap({ find($0) { role($0) == "AXOutline" } }).flatMap({ find($0) { words($0).contains { $0.hasPrefix(title) } } }), let f = frame(r) else { return false }
    click(center(f)); spin(1); return true
}
func scrollList(_ times: Int, _ step: Int32) {
    guard let r = row(2).flatMap(frame) ?? window().flatMap(frame) else { return }
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: center(r), mouseButton: .left)?.post(tap: .cghidEventTap); spin(0.1)
    for _ in 0..<times { CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: step, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap); spin(0.02) }
    spin(0.6)
}
func feedPage(_ i: Int) {
    let path = folder + "/../feed-\(label)-\(i).txt"
    try? "Made-up page \(i). The blue train leaves at noon, ticket \(i * 317). The kitchen needs \(i + 4) lemons.".write(toFile: path, atomically: true, encoding: .utf8)
    tool("/usr/bin/open", ["-e", path]); spin(1)
}

struct Count { var video = 0, sound = 0, text = 0, files = 0, newer = 0 }
func count() -> Count {
    let said = run(environment["MAKER"] ?? "", ["count", folder]).split(separator: " ").compactMap { Int($0) }
    guard said.count == 5 else { say("COUNT failed \(said)"); return Count(video: -1) }
    return Count(video: said[0], sound: said[1], text: said[2], files: said[3], newer: said[4])
}
func same(_ a: Count, _ b: Count) -> Bool { a.video == b.video && a.sound == b.sound && a.text == b.text && a.files == b.files }
func retention() -> String {
    guard let data = files.contents(atPath: folder + "/app-status.json"),
        let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return "" }
    return all["retention"] as? String ?? ""
}
let line = "Old Recordings Kept"
func linesInMenu() -> Int { refreshMenu(); return fullMenu().count { $0.contains(line) } }
func record(_ seconds: Double, _ from: Int) {
    let end = Date().addingTimeInterval(seconds)
    var page = from
    while Date() < end { notices(); feedPage(page); page += 1; spin(14) }
}
func openQuestion() -> Bool { notices(); return clickMenu(line) && wait(8) { text("date right?") } }

say("trusted \(AXIsProcessTrusted()) screen \(CGPreflightScreenCaptureAccess())")
let made = count()
say("MADE \(made)")
start()
check("waits", "Cleanup waits for an answer", wait(150) { retention().contains("confirm the date") }, retention())
check("menu", "One line in the menu", linesInMenu() == 1, top())
menuShot("menu")
check("opens", "The line opens the question", openQuestion(), page())
spin(3)
read("question")
check("counts", "It says how much would go", text("Recall can delete"))
close()
let before = count()
record(130, 1)
let ignored = count()
check("closed-keeps", "Closed without an answer: nothing deleted", same(ignored, made), "\(ignored)")
check("closed-records", "Closed without an answer: recording goes on", ignored.newer > before.newer, "\(before.newer) to \(ignored.newer)")
check("closed-quiet", "No window comes back by itself", window() == nil)
check("closed-line", "Still one line", linesInMenu() == 1)
_ = openQuestion()
check("keep", "Keep Everything for Now can be clicked", hit(reveal(byName("Keep Everything for Now"))))
spin(1)
read("kept")
check("keep-button", "Only the other button is left", byName("Keep Everything for Now") == nil && byName("Date Is Right") != nil)
close()
record(200, 20)
let kept = count()
check("keep-keeps", "After Keep: nothing deleted", same(kept, made), "\(kept)")
check("keep-records", "After Keep: recording goes on", kept.newer > ignored.newer, "\(ignored.newer) to \(kept.newer)")
check("keep-quiet", "The line stays away", linesInMenu() == 0 && window() == nil, top())
start()
check("restart", "After a restart the line is back", wait(60) { linesInMenu() == 1 }, retention())
let restarted = count()
check("restart-keeps", "After a restart: nothing deleted", same(restarted, made), "\(restarted)")
_ = openQuestion()
check("confirm", "Date Is Right can be clicked", hit(reveal(byName("Date Is Right"))))
check("confirm-deletes", "Old recordings go", wait(90) { let now = count(); return now.video == 0 && now.files < made.files }, "\(count())")
spin(10)
let after = count()
say("AFTER \(after) status \(retention())")
check("confirm-newer", "What was recorded since stays", after.newer >= restarted.newer, "\(restarted.newer) to \(after.newer)")
check("confirm-gone", "The question is gone", !text("date right?"))
read("confirmed")
close()
record(75, 60)
check("confirm-quiet", "It doesn't ask again", linesInMenu() == 0 && window() == nil, retention())
let last = count()
check("confirm-records", "Recording goes on afterwards", last.newer > after.newer, "\(after.newer) to \(last.newer)")
done()
