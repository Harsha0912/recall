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
    if path.hasSuffix("screencapture") { return }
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
func refreshMenu() {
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

if mode == "retry" {
    let config = folder + "/config.json", database = folder + "/recall.db"
    for (name, breakIt, mend) in [
        ("settings-file", { try? "{ broken".write(toFile: config, atomically: true, encoding: .utf8) }, { try? files.removeItem(atPath: config) }),
        ("history-locked-file", { setMode(database, 0) }, { setMode(database, 0o600) }),
        ("history-by-itself", { setMode(database, 0) }, { setMode(database, 0o600) }),
    ] as [(String, () -> Void, () -> Void)] {
        stop(); breakIt(); start()
        let menu = top(); say("MENU \(name) \(menu)"); menuShot("\(name)-menu")
        check("\(name).retry.shows", "Retry shows when Recall can't open its history", menu.contains("Retry"), menu)
        say("TOOLTIP \(name) \(menuBarItem().flatMap { attribute($0, "AXHelp") as? String } ?? "none")")
        other(); key(3, .maskAlternate); if !wait(4, { window() != nil }) { _ = press("Search Recall") }; spin(1)
        if window() != nil { read("\(name)-search") } else { say("search does not open") }; close()
        other(); if press("Settings"), wait(6, settings) { _ = chooseSettings("Status"); read("\(name)-status") }; close()
        other(); _ = clickMenu("Retry"); spin(5); let still = top()
        check("\(name).retry.still", "Retry with nothing fixed keeps Retry", still.contains("Retry"), still)
        let alone = name == "history-by-itself"
        other(); mend(); let clicked = alone ? false : clickMenu("Retry")
        let gone = wait(alone ? 60 : 12) { !top().contains("Retry") }
        check("\(name).retry.works", alone ? "After the fix it opens by itself" : "Retry after the fix opens the history", gone && clicked != alone, "clicked \(clicked) \(top())")
        check("\(name).retry.search", "Search shows the history again", fresh() && wait(6) { row(0) != nil }, "rows \(rowCount())"); shoot("\(name)-after"); close()
    }
    done()
}

if mode == "upgradeclean" || mode == "upgradeleftover" {
    let leftover = mode == "upgradeleftover"
    start(); let menu = top(); say("MENU \(menu)"); menuShot("menu")
    check("upgrade.opens", "An older history \(leftover ? "with an unfinished cleanup of an old copy" : "") opens in this version", !menu.contains("Retry") && !menu.contains("Database Unavailable"), menu)
    if menu.contains("Retry") {
        other(); if press("Settings"), wait(6, settings) { _ = chooseSettings("Status"); read("status") }; close()
        other(); _ = clickMenu("Retry"); spin(6); check("upgrade.retry", "Retry opens it", !top().contains("Retry"), top())
        stop(); start(); check("upgrade.reopen", "Opening Recall again opens it", !top().contains("Retry"), top())
        say("FILES \((try? files.contentsOfDirectory(atPath: folder)) ?? [])")
    }
    done()
}

if mode == "cleanup" {
    let pairing = folder + "/personal-remote-mcp.json"
    try? "{}".write(toFile: pairing, atomically: true, encoding: .utf8); setMode(pairing, 0o600)
    start(); tool("/usr/bin/chflags", ["uchg", pairing])
    other(); check("cleanup.settings", "Settings opens", press("Settings") && wait(6, settings))
    _ = chooseSettings("Cloud AI"); read("cloud-page")
    _ = hit(byName("Manage") ?? byName("Set Up")); spin(2); read("remote-page")
    check("cleanup.stop", "Stop and Revoke says the removal failed", hit(byName("Stop and Revoke")) && wait(5) { text("Removal failed") }, lines().joined(separator: " | ")); shoot("removal-failed")
    close(); other(); _ = clickMenu("Quit Recall"); spin(4)
    check("cleanup.running", "Recall stays open", process.isRunning)
    guard process.isRunning else { tool("/usr/bin/chflags", ["nouchg", pairing]); done() }
    check("cleanup.window", "A window opens by itself and says what to do", wait(6) { text("Restore write access") || text("Keep Recall open") }); read("cleanup-window")
    close(); let menu = top(); say("MENU cleanup \(fullMenu())"); menuShot("cleanup-menu")
    check("cleanup.menu", "The menu says Remote Cleanup Pending with both choices", menu.contains("Remote Cleanup Pending") && menu.contains("Remote Cleanup…") && menu.contains("Retry Quit"), menu)
    other(); check("cleanup.opens", "Remote Cleanup… opens the page that explains it", clickMenu("Remote Cleanup") && wait(5) { text("Keep Recall open") }); read("cleanup-page")
    _ = hit(byName("Retry Quit")); spin(4); check("cleanup.retry.locked", "Retry Quit with nothing fixed keeps Recall open", process.isRunning)
    other(); _ = clickMenu("Retry Quit"); spin(4); check("cleanup.menu.locked", "Retry Quit in the menu with nothing fixed keeps Recall open", process.isRunning)
    tool("/usr/bin/chflags", ["nouchg", pairing]); other()
    check("cleanup.quits", "Retry Quit after the fix quits", clickMenu("Retry Quit") && wait(20) { !process.isRunning })
    check("cleanup.gone", "The saved pairing is gone", !files.fileExists(atPath: pairing)); done()
}

if mode == "delete" {
    let old = folder + "/recall.db-backup-20261220-120000", other_ = folder + "/my-own-copy"
    try? "made-up old copy".write(toFile: old, atomically: true, encoding: .utf8); setMode(old, 0o600)
    try? files.linkItem(atPath: old, toPath: other_)
    start(); other(); _ = deep("Last 5 Minutes"); wait(5) { window() != nil }; spin(0.5)
    check("delete.done", "Delete finishes and says so", hit(byName("Delete")) && wait(25) { text("eleted") && byName("Delete") == nil }); read("delete-result")
    if let ok = byName("OK") ?? byName("Done") { _ = hit(ok) } else { key(36, []) }; spin(1)
    let menu = top(); menuShot("delete-menu")
    check("delete.shows", "Deletion Incomplete… shows when an old copy can't be removed", menu.contains("Deletion Incomplete"), menu)
    other(); check("delete.opens", "It opens Settings > Status", clickMenu("Deletion Incomplete") && wait(6, settings) && page() == "Status", page())
    check("delete.explains", "The page says an old copy may still hold deleted history", text("old database copy")); read("delete-page"); close()
    try? files.removeItem(atPath: other_); try? files.removeItem(atPath: old); spin(8)
    say("AFTER REMOVING THE COPIES, still open: \(top())")
    stop(); start(); let reopened = top()
    check("delete.clears", "The warning goes away after the copies are gone and Recall is opened again", !reopened.contains("Deletion Incomplete"), reopened); maker("pending")
    if reopened.contains("Deletion Incomplete") {
        other(); _ = deep("Last 5 Minutes"); wait(5) { window() != nil }; _ = hit(byName("Delete")); wait(25) { text("eleted") && byName("Delete") == nil }; key(36, []); spin(1)
        check("delete.again", "Deleting once more clears it", !top().contains("Deletion Incomplete"), top())
    }
    done()
}

if mode == "limited" {
    let media = folder + "/media"
    environment["RECALL_LAUNCH5_NO_MIC"] = "1"; environment["RECALL_VIDEO_SEGMENT_SECONDS"] = "10"
    cli("resume"); start(); for i in 1...3 { feedPage(i); spin(5) }
    say("MENU before \(top())")
    other(); if press("Settings"), wait(6, settings) { _ = chooseSettings("Status"); read("before-status") }; close()
    let folders = [media] + ((files.enumerator(atPath: media)?.allObjects as? [String]) ?? []).map { media + "/" + $0 }.filter { var d: ObjCBool = false; return files.fileExists(atPath: $0, isDirectory: &d) && d.boolValue }
    for f in folders.reversed() { setMode(f, 0o500) }
    var i = 10
    let broken = wait(100) { i += 1; feedPage(i); spin(3); return top().contains("Review Status") }
    check("status.shows", "Review Status… shows when pictures can't be saved", broken, top()); menuShot("status-menu")
    if broken { other(); check("status.opens", "It opens Settings > Status", clickMenu("Review Status") && wait(6, settings) && page() == "Status", page()); read("status-page"); close() }
    for f in folders { setMode(f, 0o700) }
    let healed = wait(90) { i += 1; feedPage(i); spin(3); return !top().contains("Review Status") }
    check("status.clears", "It goes away once saving works again", healed, top())
    cli("call-mode", "on"); spin(45); let calm = top(); say("MENU call mode, no private window \(calm)")
    other(); if press("Settings"), wait(6, settings) { _ = chooseSettings("Status"); read("sound-before") }; close()
    tool("/usr/bin/open", ["-a", "Safari"]); wait(15) { frontName() == "Safari" }; spin(3); key(45, [.maskCommand, .maskShift]); spin(3)
    tool("/usr/sbin/screencapture", ["-x", "\(pictures)/\(label)-private-window.png"])
    let limited = wait(60) { top().contains("System Audio Limited") }
    check("audio.shows", "System Audio Limited… shows with a private browser window open", limited, "\(top()) | before: \(calm)"); menuShot("audio-menu")
    if limited { other(); check("audio.opens", "It opens Settings > Status", clickMenu("System Audio Limited") && wait(6, settings) && page() == "Status", page()); read("audio-page"); close() }
    if let s = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.Safari" }) { s.terminate() }
    check("audio.clears", "It goes away after the browser quits", wait(90) { !top().contains("System Audio Limited") }, top()); done()
}

if mode == "permission" {
    cli("resume")
    var args = ["-n", app]; for k in ["RECALL_DATA_DIR", "RECALL_KEYCHAIN_SERVICE", "RECALL_MODELS_DIR", "RECALL_TEST_HOOKS"] { args += ["--env", "\(k)=\(environment[k] ?? "")"] }
    environment["RECALL_LAUNCH5_NO_MIC"] = "1"; args += ["--env", "RECALL_LAUNCH5_NO_MIC=1"]
    tool("/usr/bin/open", args)
    func ours() -> NSRunningApplication? { NSWorkspace.shared.runningApplications.first { $0.bundleURL?.path == app } }
    guard wait(20, { ours() != nil }), let mine = ours() else { check("permission.start", "Recall starts from Finder's way of opening", false); done() }
    recall = AXUIElementCreateApplication(mine.processIdentifier); AXUIElementSetMessagingTimeout(recall, 5); wait(20) { menuBarItem() != nil }; spin(8)
    func finish() -> Never { mine.terminate(); wait(8) { mine.isTerminated }; if !mine.isTerminated { mine.forceTerminate() }; for s in NSWorkspace.shared.runningApplications where s.bundleIdentifier == "com.apple.systempreferences" { s.terminate() }; say("END good \(good) bad \(bad)"); exit(0) }
    let menu = top(); menuShot("permission-menu"); tool("/usr/sbin/screencapture", ["-x", "\(pictures)/\(label)-screen.png"])
    check("permission.shows", "Review Permissions… shows when access is missing", menu.contains("Review Permissions"), menu)
    guard menu.contains("Review Permissions") else { skip("guide", "this cloud Mac already allows the app"); finish() }
    other(); check("permission.opens", "It opens Settings > Permissions", clickMenu("Review Permissions") && wait(6, settings) && page() == "Permissions", page()); read("permission-page")
    func guide() -> AXUIElement? { kids(recall, "AXWindows").first { find($0) { words($0).contains { $0.contains("into the list") || $0.contains("with the + button") || $0.contains("to Applications first") } } != nil } }
    func inGuide(_ start: String) -> AXUIElement? { guide().flatMap { find($0) { role($0) == "AXButton" && words($0).contains { $0.hasPrefix(start) } } } }
    func says(_ part: String) -> Bool { guide().flatMap { find($0) { words($0).contains { $0.contains(part) } } } != nil }
    func screen(_ name: String) { tool("/usr/sbin/screencapture", ["-x", "\(pictures)/\(label)-\(name).png"]) }
    func tapAX(_ e: AXUIElement?) -> Bool { guard let e, let f = frame(e), f.width > 0 else { return false }; click(center(f)); spin(1); return true }
    for (name, button) in [("accessibility", "Allow Accessibility"), ("screen", "Allow Screen")] {
        for _ in 0..<3 where window() == nil || !settings() { other(); _ = clickMenu("Review Permissions"); wait(5, settings) }
        spin(1); guard let allow = byName(button) else { skip("guide.\(name)", "no \(button) button: \(buttons())"); continue }
        _ = hit(allow); let up = wait(25) { guide() != nil }; spin(2); screen("guide-\(name)")
        check("guide.\(name).opens", "Allow opens System Settings with the guide", up && NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.apple.systempreferences" })
        guard up, let g = guide(), let f = frame(g) else { continue }
        say("GUIDE \(name) \(f) \(find(g) { role($0) == "AXStaticText" }.map { words($0) } ?? [])")
        let tile = CGPoint(x: f.minX + 60, y: f.minY + 78), away = CGPoint(x: 40, y: (NSScreen.screens.first?.frame.height ?? 800) - 60)
        drag(tile, away); spin(2); check("guide.\(name).dragback", "Letting go outside the list brings the picture back", says("into the list")); screen("guide-\(name)-after-drag")
        check("guide.\(name).steps", "Can't drag it? shows the steps", tapAX(inGuide("Can’t drag it?")) && says("with the + button")); screen("guide-\(name)-steps")
        check("guide.\(name).back", "Back to dragging goes back", tapAX(inGuide("Back to dragging")) && says("into the list"))
        check("guide.\(name).close", "The x closes the guide", tapAX(inGuide("Close")) && wait(3) { guide() == nil })
        spin(3); check("guide.\(name).stays", "It stays closed", guide() == nil)
    }
    check("guide.unchanged", "The test gave no access", top().contains("Review Permissions"), top()); finish()
}

if mode == "replace" {
    let place_ = folder + "-claude", saved = place_ + "/.claude.json", refuse = place_ + "/refuse"
    try? files.createDirectory(atPath: place_, withIntermediateDirectories: true)
    try? #"{"theme":"dark","mcpServers":{"other":{"type":"stdio","command":"/usr/bin/true","args":[]},"recall":{"type":"stdio","command":"/made/up/old-recall","args":["mcp"]}}}"#.write(toFile: saved, atomically: true, encoding: .utf8)
    environment["CLAUDE_CONFIG_DIR"] = place_; environment["PATH"] = (environment["STAND_IN"] ?? "") + ":/usr/bin:/bin"
    func now() -> String { (try? String(contentsOfFile: saved, encoding: .utf8)) ?? "none" }
    let first = now(); files.createFile(atPath: refuse, contents: nil)
    start(); check("replace.welcome", "The welcome window opens", wait(15) { window() != nil }); spin(1.5)
    check("replace.asks", "Connect finds the other entry and asks first", hit(reveal(byName("Connect"))) && wait(15) { byName("Replace Entry") != nil } && now() == first); _ = reveal(byName("Replace Entry")); read("replace-question")
    check("replace.failed", "If Claude Code refuses, the old entry stays and Recall says so", hit(reveal(byName("Replace Entry"))) && wait(20) { text("your old one is still there") } && now().contains("old-recall")); read("replace-refused"); say("ENTRY after refusal \(now().prefix(500))")
    try? files.removeItem(atPath: refuse)
    check("replace.asks.again", "Connect asks again", hit(reveal(byName("Connect"))) && wait(15) { byName("Replace Entry") != nil })
    check("replace.works", "Replace Entry puts Recall's own entry there", hit(reveal(byName("Replace Entry"))) && wait(20) { text("Added to Claude Code") } && now().contains("Contents/MacOS/recall") && !now().contains("old-recall")); read("replace-done"); say("ENTRY after \(now().prefix(700))")
    check("replace.others", "Other entries and settings stay", now().contains("\"other\"") && now().contains("theme"))
    check("replace.button", "The button says Added", byName("Added") != nil)
    say("LEFT IN THE FOLDER \((try? files.contentsOfDirectory(atPath: place_)) ?? [])"); done()
}

if mode == "search" {
    start(); guard openRows() else { check("search.open", "Search opens with history", false); done() }
    _ = fresh(); maker("break"); type(kas)
    check("try.shows", "A failed search says so and offers Try Again", wait(12) { byName("Try Again") != nil }, lines().prefix(8).joined(separator: " | ")); read("search-failed")
    if byName("Try Again") != nil {
        _ = hit(byName("Try Again")); spin(3); check("try.still", "Try Again with nothing fixed says it again", byName("Try Again") != nil)
        maker("mend"); check("try.works", "Try Again after the fix finds the moments", hit(byName("Try Again")) && wait(10) { row(0) != nil } && query() == "kas", "rows \(rowCount()) words \(query())"); shoot("search-mended")
    } else { maker("mend") }
    _ = fresh(); type(kas); spin(1); _ = choose(byName("Search filters"), ["Search by", "Meaning"]); spin(3); say("MEANING try again \(byName("Try Again") != nil)"); read("meaning")
    if byName("Try Again") != nil { check("meaning.leave", "Reset gets back to results", hit(byName("Reset")) && wait(8) { row(0) != nil }) }
    _ = openRows(); let before = lab(row(0)); scrollList(40, -120); let latest = byID("recall.search.latest")
    check("latest.shows", "Latest shows after scrolling down", latest != nil, words(latest ?? recall).joined(separator: ",")); shoot("latest")
    if latest != nil { check("latest.works", "Latest goes back to the newest", hit(latest) && wait(4) { byID("recall.search.latest") == nil } && lab(row(0)) == before, lab(row(0))); shoot("latest-after") }
    _ = openRows(); _ = hit(byName("Pin Quick Search")); scrollList(40, -120); cli("resume")
    var i = 20
    func offer() -> String { byID("recall.search.latest").map { words($0).joined(separator: ",") } ?? "none" }
    let arrived = wait(90) { i += 1; feedPage(i); spin(4); return offer().contains("new moment") }
    check("new.shows", "New recordings while scrolled down show as new", arrived, offer()); shoot("new-moments")
    if arrived { let r = hit(byID("recall.search.latest")); check("new.works", "Clicking it shows them at the top", r && wait(8) { lab(row(0)) != before && byID("recall.search.latest") == nil }, "\(offer()) first \(lab(row(0)).prefix(120))"); shoot("new-moments-after") }
    cli("pause"); done()
}

if mode == "picture" {
    let video = folder + "/media/video", aside = folder + "/video-aside"
    maker("moment", "zebra lantern without a picture", "20"); environment["RECALL_VIDEO_SEGMENT_SECONDS"] = "10"; cli("resume"); start()
    for i in 40...49 { feedPage(i); spin(5) }
    cli("pause"); spin(12); stop()
    func openPage() -> Bool {
        guard fresh() else { return false }
        type([17, 34, 8, 40, 14, 17]); guard wait(8, { row(0) != nil }) else { return false }; spin(1.5)
        key(125, []); spin(0.3); key(15, .maskCommand); let up = wait(6, timeline); spin(2.5); return up
    }
    let picture = { byID("recall.search.timeline.frame") != nil }
    start(); check("picture.normal", "The Timeline shows the picture", openPage() && wait(8, picture)); read("picture-normal"); close(); stop()
    do { try files.moveItem(atPath: video, toPath: aside) } catch { say("move failed \(error)") }
    start(); check("picture.failed", "A missing picture says so and offers Try Again", openPage() && wait(10) { byID("recall.search.timeline.frame.retry") != nil }); read("picture-missing")
    if byID("recall.search.timeline.frame.retry") != nil {
        _ = hit(byID("recall.search.timeline.frame.retry")); spin(2); check("picture.still", "Try Again with nothing fixed says it again", byID("recall.search.timeline.frame.retry") != nil)
        try? files.removeItem(atPath: video); do { try files.moveItem(atPath: aside, toPath: video) } catch { say("move back failed \(error)") }
        check("picture.works", "Try Again after the fix shows the picture", hit(byID("recall.search.timeline.frame.retry")) && wait(8, picture)); shoot("picture-back")
    }
    done()
}
if mode == "leftovers" {
    maker("moment", "zebra lantern without a picture", "20"); start()
    guard openRows() else { check("search.open", "Search opens with history", false); done() }
    check("remove.filter", "A filter can be set", choose(byName("Search filters"), ["Search by", "Phrase"])); type([7, 6, 16, 7, 38, 12, 7, 6]); spin(2.5); let typed = query(); read("no-matches")
    check("remove.shows", "No matches with a filter offers Remove Filters", text("No matches") && byName("Remove Filters") != nil)
    check("remove.works", "Remove Filters removes the filter and keeps the words", hit(byName("Remove Filters")) && wait(3) { byName("Remove Phrase") == nil } && query() == typed, query()); spin(1.5); read("filters-removed")
    _ = fresh(); type([6, 14, 11, 15, 0]); wait(8) { row(0) != nil }; spin(1.5); say("FIRST \(lab(row(0)).prefix(120))"); key(15, .maskCommand); wait(6, timeline)
    check("again.shows", "A moment without a picture offers Check Again", wait(25) { byID("recall.search.timeline.frame.check") != nil }); read("no-frame")
    if byID("recall.search.timeline.frame.check") != nil {
        check("again.looks", "Check Again looks for one", hit(byID("recall.search.timeline.frame.check")) && wait(3) { text("Looking for saved frames") }); shoot("looking")
        check("again.ends", "It says so again when there is none", wait(30) { byID("recall.search.timeline.frame.check") != nil })
    }
    done()
}
if mode.hasPrefix("result") {
    let old = folder + "/recall.db-backup-20261220-120000", link = folder + "/my-own-copy"
    start()
    for (name, title) in [("plain", "Deletion result"), ("problem", "Recall could not delete everything"), ("plain-again", "Deletion result"), ("elsewhere", "Deletion result")] {
        if name == "problem" { try? "made-up old copy".write(toFile: old, atomically: true, encoding: .utf8); try? files.linkItem(atPath: old, toPath: link) }
        if name == "plain-again" { try? files.removeItem(atPath: link); try? files.removeItem(atPath: old) }
        other(); _ = deep("Last 5 Minutes"); wait(5) { window() != nil }; spin(0.5)
        say("\(name) question: front \(frontName()) active \(attribute(recall, "AXFrontmost") as? Bool ?? false)")
        guard let f = byName("Delete").flatMap(frame) else { check("\(name).question", "The question opens", false); continue }
        click(center(f)); if name == "elsewhere" { tool("/usr/bin/open", ["-a", "Calculator"]) }
        guard wait(25, { text(title) }) else { check("\(name).shows", "The result shows", false, lines().joined(separator: " | ")); continue }
        spin(1); say("\(name) result: front \(frontName()) active \(attribute(recall, "AXFrontmost") as? Bool ?? false)")
        if name == "elsewhere" { check("elsewhere.polite", "The result doesn't take the keyboard from another app", frontName() == "Calculator", frontName()) }
        func ok() { if let b = byName("OK").flatMap(frame) { click(center(b)); spin(1.2) } }
        ok(); let once = window() == nil
        if name != "elsewhere" { check("\(name).once", "One click on OK closes the result", once) } else { say("elsewhere closed after one click \(once)") }
        if !once { ok(); check("\(name).twice", "A second click closes it", window() == nil) }
        spin(0.5); if name != "elsewhere" { check("\(name).back", "The app from before is in front again", frontName() == "TextEdit", frontName()) }
    }
    for a in NSWorkspace.shared.runningApplications where a.bundleIdentifier == "com.apple.calculator" { a.terminate() }
    done()
}

if mode == "again" {
    maker("moment", "zebra lantern without a picture", "20"); start()
    guard openRows() else { check("search.open", "Search opens with history", false); done() }
    type([6, 14, 11, 15, 0]); wait(8) { row(0) != nil }; spin(1.5); key(15, .maskCommand); wait(6, timeline)
    check("again.shows", "A moment without a picture offers Check Again", wait(25) { byName("Check Again") != nil })
    check("again.looks", "Check Again looks for one", hit(byName("Check Again")) && wait(3) { text("Looking for saved frames") }); read("looking")
    check("again.ends", "It says so again when there is none", wait(30) { byName("Check Again") != nil }); done()
}

if mode == "unsaved" {
    let media = folder + "/media"
    environment["RECALL_LAUNCH5_NO_MIC"] = "1"; environment["RECALL_VIDEO_SEGMENT_SECONDS"] = "10"
    cli("resume"); start(); for i in 1...3 { feedPage(i); spin(4) }
    tool("/usr/bin/chflags", ["-R", "uchg", media])
    var i = 10
    let broken = wait(100) { i += 1; feedPage(i); spin(3); return top().contains("Review Status") }
    check("status.shows", "Review Status… shows when pictures can't be saved", broken, top())
    if !broken { other(); if press("Settings"), wait(6, settings) { _ = chooseSettings("Status"); read("status-now") }; close() }
    if broken { other(); check("status.opens", "It opens Settings > Status", clickMenu("Review Status") && wait(6, settings) && page() == "Status", page()); read("status-page"); close() }
    tool("/usr/bin/chflags", ["-R", "nouchg", media])
    let healed = wait(90) { i += 1; feedPage(i); spin(3); return !top().contains("Review Status") }
    if broken { check("status.clears", "It goes away once saving works again", healed, top()) }
    done()
}
say("UNKNOWN \(mode)"); exit(64)
