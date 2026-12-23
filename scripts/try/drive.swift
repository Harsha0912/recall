import AppKit
import ApplicationServices

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments
let app = arguments[1], folder = arguments[2], service = arguments[3], models = arguments[4], pictures = arguments[5], label = arguments[6]
let mode = arguments[7]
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
var heldKeys = 0, keepHeld = false
func click(_ point: CGPoint) {
    for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        if type == .leftMouseDown, let f = event?.flags.rawValue, f & 0x1e0000 != 0 { heldKeys += 1; if keepHeld { print("HELD KEYS \(String(f, radix: 16))") } }
        if !keepHeld { event?.flags = [] }
        event?.post(tap: .cghidEventTap)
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

if mode.hasSuffix("dark") { tool("/usr/bin/defaults", ["write", "-g", "AppleInterfaceStyle", "-string", "Dark"]) }
say("system style \(UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleInterfaceStyle"] ?? "light")")
try process.run()
defer { process.terminate(); process.waitUntilExit() }
var recall = AXUIElementCreateApplication(process.processIdentifier)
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
func finish(_ name: String) {
    guard wait(8, settingsShown) else { say("\(name) settings never opened"); shoot("\(name)-missing"); return }
    sample("\(name)+0.0"); spin(0.5); sample("\(name)+0.5"); spin(1); sample("\(name)+1.5"); shoot("\(name)-opened")
    let list = window().flatMap { find($0) { role($0) == "AXOutline" } }
    if let row = list.flatMap({ kids($0, "AXSelectedRows").first }), let place = frame(row) {
        click(center(place)); spin(0.5); sample("\(name) after click"); shoot("\(name)-clicked")
    } else { say("\(name) no selected row") }
    close()
    say("\(name) closed, front=\(frontName())")
}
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
func tabs(_ name: String, limit: Int = 45) {
    guard let w = window() else { return }
    var path: [String] = [], start: String?
    for _ in 0..<limit {
        key(48, []); spin(0.06)
        guard let f = element(recall, "AXFocusedUIElement") else { path.append("nothing"); continue }
        let place = frame(f) ?? .zero, at = "\(short(f))@\(Int(place.minX)),\(Int(place.minY))"
        if start == nil { start = at } else if at == start { break }
        path.append(short(f))
    }
    let seen = Set(path)
    let missed = everyControl(w).filter { (attribute($0, "AXEnabled") as? Bool) != false }.map(short).filter { !seen.contains($0) }
    say("TABS \(name) \(path.count) stops: \(path.map { String($0) }.joined(separator: " > ").prefix(1500))")
    say("TABS \(name) never reached \(missed.count): \(Array(Set(missed)).sorted().prefix(25))")
}
wait(40) { menuBarItem() != nil }
if mode != "btn-welcome" { spin(6) }
func place() -> CGRect { window().flatMap(frame) ?? .zero }
if mode.hasPrefix("btn") {
    let part = String(mode.dropFirst(4))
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
        find(recall) { role($0) == "AXMenuItem" && words($0).contains { $0 == title || (title != "Screen" && $0.hasPrefix(title)) } && (frame($0)?.height ?? 0) > 5 && (frame($0)?.minY ?? 0) > 5 && (frame($0)?.width ?? 0) > 20 }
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

    func inBar(_ title: String) -> CGRect? {
        guard let bar = menuBarItem(), let e = find(bar, { role($0) == "AXMenuItem" && words($0).contains { $0.hasPrefix(title) } && (frame($0)?.height ?? 0) > 5 && (frame($0)?.width ?? 0) > 20 && (frame($0)?.minY ?? 0) > 5 }) else { return nil }
        return frame(e)
    }
    func mouse(_ path: [String]) -> Bool {
        guard let bar = menuBarItem(), let place = frame(bar) else { say("menu bar item missing"); return false }
        for attempt in 1...4 {
            click(center(place))
            if wait(1.5, { inBar("Quit Recall") != nil }) { if attempt > 1 { say("MISSED \(attempt - 1) clicks before \(path)") }; break }
            spin(0.6)
        }
        spin(0.4)
        for (i, title) in path.enumerated() {
            var spot: CGRect?
            guard wait(3, { spot = inBar(title); return spot != nil }), let spot else { say("mouse: \(title) not shown"); tool("/usr/sbin/screencapture", ["-x", "\(pictures)/\(label)-no-\(title.prefix(8).replacingOccurrences(of: " ", with: "")).png"]); key(53, []); spin(0.2); key(53, []); spin(0.3); return false }
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: center(spot), mouseButton: .left)?.post(tap: .cghidEventTap); spin(0.6)
            if i == path.count - 1 { click(center(spot)); spin(0.5) }
        }
        return true
    }
    func saved() -> [String: Any] { (try? Data(contentsOf: URL(fileURLWithPath: folder + "/control.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:] }
    func isPaused() -> Bool { saved()["paused"] as? Bool ?? false }
    func note() -> String {
        guard let edit = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.TextEdit" }) else { return "no TextEdit" }
        let e = AXUIElementCreateApplication(edit.processIdentifier)
        return element(e, "AXFocusedWindow").flatMap { find($0) { role($0) == "AXTextArea" } }.map { value($0) } ?? "no text"
    }
    func savedRows() -> Int { _ = fresh(); spin(1); let n = rowCount(); shoot("rows-\(shots)"); close(); return n }

    if part == "own" {
        let book = folder + "/../walk-words.json", cliPath = app + "/Contents/MacOS/recall"
        var seen: [String: [Double]] = (try? Data(contentsOf: URL(fileURLWithPath: book))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: [Double]] } ?? [:]
        func keep() { try? JSONSerialization.data(withJSONObject: seen).write(to: URL(fileURLWithPath: book)) }
        func run(_ path: String, _ args: [String], _ limit: Double = 40) -> String {
            let p = Process(), out = folder + "/../walk-out.txt"; p.executableURL = URL(fileURLWithPath: path); p.arguments = args; p.environment = environment
            FileManager.default.createFile(atPath: out, contents: nil); let h = FileHandle(forWritingAtPath: out); p.standardOutput = h; p.standardError = h; p.standardInput = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return "COULD NOT RUN" }
            if !wait(limit, { !p.isRunning }) { p.terminate(); spin(1); if p.isRunning { kill(p.processIdentifier, SIGKILL) }; return "TOOK LONGER THAN \(Int(limit)) s" }
            return (try? String(contentsOfFile: out, encoding: .utf8)) ?? "NO OUTPUT"
        }
        func cli(_ args: String...) -> String { run(cliPath, args) }
        func flat(_ s: String, _ n: Int = 220) -> String { String(s.split(whereSeparator: \.isNewline).joined(separator: " / ").prefix(n)) }
        func finds(_ word: String) -> Bool? {
            let s = run(cliPath, ["search", word, "--mode", "keyword", "--json"])
            if s.lowercased().contains(word) { return true }
            if s.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[") { return false }
            say("search \(word) answered \(flat(s))"); return nil
        }
        func foundSoon(_ word: String) -> Bool { let end = Date().addingTimeInterval(15); while Date() < end { if finds(word) == true { return true }; spin(1) }; return false }
        func ai(_ tool: String, _ args: String) -> String { run("/usr/bin/python3", [folder + "/../mcp.py", cliPath, tool, args]) }
        func aiFinds(_ word: String) -> Bool? {
            let s = ai("search", "{\"q\":\"\(word)\",\"mode\":\"keyword\",\"kind\":\"screen\"}")
            guard s.hasPrefix("ANSWER") else { say("AI search \(word) answered \(flat(s))"); return nil }
            return s.lowercased().contains("\(word).txt") || s.lowercased().contains("the \(word) page") || s.lowercased().contains("**\(word)**")
        }
        func stamp(_ d: Date) -> String { ISO8601DateFormatter().string(from: d) }
        func rows(_ from: Date, _ to: Date) -> String { flat(cli("debug", "rows", "--from", stamp(from), "--to", stamp(to))) }
        func nothing(_ s: String) -> Bool { s.contains("moments 0, frames 0, audio clips 0") }
        func edit() -> NSRunningApplication? { NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.TextEdit" } }
        func clear() { edit()?.terminate(); if !wait(5, { edit() == nil }) { edit()?.forceTerminate(); wait(4) { edit() == nil } }; spin(1) }
        func page(_ word: String, _ seconds: Double = 12, remember: Bool = true) -> (Date, Date) {
            let file = folder + "/../\(word).txt"
            try? "The \(word) page.\nThis is made-up text about a \(word), number \(word.count * 317).\n".write(toFile: file, atomically: true, encoding: .utf8)
            clear(); tool("/usr/bin/open", ["-e", file]); wait(10) { frontName() == "TextEdit" }; let from = Date(); spin(seconds); let to = Date()
            if remember { seen[word] = [from.timeIntervalSince1970, to.timeIntervalSince1970]; keep() }
            return (from, to)
        }
        let codes: [Character: CGKeyCode] = ["a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46]
        func windowFinds(_ word: String, _ picture: Bool = false) -> Bool? {
            guard fresh() else { say("search window did not open"); return nil }
            type(word.compactMap { codes[$0] }); guard wait(4, { query() == word }) else { say("search field holds \(query()) not \(word)"); return nil }
            func hit() -> Bool { (0..<6).contains { i in row(i).flatMap { r in find(r) { words($0).contains { $0.lowercased().contains(word) } } } != nil } }
            let yes = wait(5, hit); if picture { spin(1); shoot("search-\(word)") }; close(); return yes
        }
        func wall(_ t: Double) -> String { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f.string(from: Date(timeIntervalSince1970: t)) }
        func pictureOf(_ word: String, _ name: String) -> Bool {
            guard let t = seen[word] else { return false }
            let out = "\(pictures)/\(label)-saved-\(name).png"; let s = cli("frame", "--at", wall((t[0] + t[1]) / 2), "--out", out); say("saved picture of \(word): \(flat(s))")
            return FileManager.default.fileExists(atPath: out)
        }
        func quit() -> Bool { clear(); other(); let asked = mouse(["Quit Recall"]) || press("Quit Recall"); return asked && wait(40) { !process.isRunning } }
        func all(_ expected: [String]) -> [String] { expected.filter { !foundSoon($0) } }
        func answer(_ title: String, _ limit: Double = 6) -> Bool {
            func b() -> AXUIElement? { find(recall) { role($0) == "AXButton" && words($0).contains(title) } }
            guard wait(limit, { b() != nil }) else { return false }; spin(0.5); let ok = hit(b()); spin(0.6); return ok
        }
        func alive(_ id: String) { check("\(id).alive", "Recall is still running", process.isRunning) }
        func pageOf(_ title: String) -> Bool {
            if !settings() { other(); _ = press("Settings"); guard wait(8, settings) else { return false }; spin(1) }
            let ok = hit(window().flatMap { find($0) { role($0) == "AXOutline" } }.flatMap { find($0) { words($0).contains(title) } }); spin(1); return ok
        }
        func answers(_ word: String, _ from: Date, _ to: Date, own: Bool = true) -> Int? {
            let s = ai("search", "{\"q\":\"\(word)\",\"mode\":\"keyword\",\"kind\":\"screen\"\(own ? ",\"app\":\"Recall\"" : ""),\"since\":\"\(stamp(from))\",\"until\":\"\(stamp(to))\",\"limit\":100}")
            guard s.hasPrefix("ANSWER"), s.contains("\"results\"") else { say("search \(word) answered \(flat(s))"); return nil }
            return s.components(separatedBy: "\"kind\":\"screen\"").count - 1
        }
        func activity(_ from: Date, _ to: Date) -> String { ai("get_recent_activity", "{\"since\":\"\(stamp(from))\",\"until\":\"\(stamp(to))\"}") }
        func choice() -> AXUIElement? { byID("recall.settings.ownWindows") ?? window().flatMap { find($0) { role($0) == "AXPopUpButton" && ["Off", "While Marking", "Always"].contains(value($0)) } } }
        func shownChoice() -> String { let c = choice(); return value(c.flatMap { role($0) == "AXPopUpButton" ? $0 : find($0) { role($0) == "AXPopUpButton" } } ?? c) }
        func savedChoice() -> String { saved()["ownWindows"] as? String ?? "off" }
        func turn(_ title: String, _ word: String) -> Bool {
            for attempt in 1...2 {
                close(); other(); guard pageOf("Recording") else { say("Recording page did not open"); continue }
                guard let box = choice() else { say("choice not found, popups \(window().map { w in everyControl(w).filter { role($0) == "AXPopUpButton" }.map { "\(named($0))=\(value($0))" } } ?? [])"); continue }
                let target = role(box) == "AXPopUpButton" ? box : (find(box) { role($0) == "AXPopUpButton" } ?? box)
                AXUIElementPerformAction(target, "AXScrollToVisible" as CFString); spin(0.6)
                if attempt == 1 { _ = choose(target, [title]) } else {
                    DispatchQueue.global().async { AXUIElementPerformAction(target, "AXPress" as CFString) }; spin(1)
                    if let item = find(target, { role($0) == "AXMenuItem" && words($0).contains(title) }) { DispatchQueue.global().async { AXUIElementPerformAction(item, "AXPress" as CFString) } }; spin(1)
                }
                if wait(6, { savedChoice() == word && shownChoice() == title }) { shoot("choice-\(word)-\(shots)"); say("choice is \(title), saved \(savedChoice()), attempt \(attempt)"); return true }
                say("attempt \(attempt): shown \(shownChoice()), saved \(savedChoice())"); key(53, []); spin(0.5)
            }
            shoot("choice-missed"); return false
        }
        func showWindows(_ name: String) -> (Date, Date) {
            close(); clear(); spin(3); let from = Date()
            for title in ["Storage", "Shortcuts", "Permissions"] { _ = pageOf(title); check("\(name).front.\(title)", "\(title) is open in front", settings() && (attribute(recall, "AXFrontmost") as? Bool ?? false)); spin(9); if title == "Storage" { shoot("\(name)-storage"); seen["own-\(name)"] = [Date().timeIntervalSince1970 - 5, Date().timeIntervalSince1970 - 3]; keep() } }
            close(); _ = fresh(); type("heron".compactMap { codes[$0] }); _ = wait(4) { query() == "heron" && row(0) != nil }; spin(9); shoot("\(name)-search"); close(); spin(7); return (from, Date())
        }
        func report(_ name: String, _ span: (Date, Date)) -> Int? {
            var total = 0
            for word in ["Storage", "Shortcuts", "Permissions", "Search"] { guard let n = answers(word, span.0, span.1), let any = answers(word, span.0, span.1, own: false) else { return nil }; say("\(name): '\(word)' in Recall's windows \(n), in any app \(any)"); total += n }
            say("\(name): activity \(flat(activity(span.0, span.1), 700))"); say("\(name): \(rows(span.0, span.1))"); return total
        }
        func give(_ code: Int32, _ why: String) -> Never { say("STOPPED: \(why)"); say("END good \(good) bad \(bad)"); process.terminate(); exit(code) }

        wait(20) { window() != nil }; spin(1); if let f = window().flatMap(frame) { click(CGPoint(x: f.midX, y: f.minY + 14)) }; spin(0.6)
        _ = hit(byName("Start recording")); wait(12) { text("Recording requested") || text("can’t record yet") }; spin(1); shoot("welcome-done"); say("setup closed by Done \(hit(byName("Done"))) or Later \(window() != nil && hit(byName("Later")))"); spin(3)
        _ = page("heron", 14); guard foundSoon("heron") else { check("own.records", "A page is recorded", false); say("STATUS \(flat(cli("status"), 900))"); give(4, "nothing is recorded here, so nothing below would count") }
        check("own.records", "A page is recorded", true); close(); other(); _ = pageOf("Recording"); shoot("recording-page")
        guard choice() != nil else { give(5, "the choice was not found") }
        check("own.start.off", "It starts switched off", savedChoice() == "off" && shownChoice() == "Off", "shown \(shownChoice()), saved \(savedChoice())")

        let first = showWindows("off"); check("own.off.live", "Still off afterwards", savedChoice() == "off"); _ = page("maple", 14); check("own.off.records", "Recording was running all along", foundSoon("maple"))
        let none = report("off", first); check("own.off.none", "OFF: nothing of Recall's windows is saved", none == 0, "\(none.map(String.init) ?? "no answer")")

        guard turn("Always", "always") else { give(5, "the choice could not be switched to Always") }
        check("own.on.switched", "Switched to Always, shown and saved", true)
        let second = showWindows("on"); let some = report("on", second); check("own.on.saved", "ON: Recall's windows are saved", (some ?? 0) > 0, "\(some.map(String.init) ?? "no answer")")
        for word in ["Storage", "Shortcuts", "Permissions"] { let n = answers(word, second.0, second.1); check("own.on.\(word)", "ON: the \(word) page can be found", (n ?? 0) > 0, "\(n ?? -1)") }
        let quick = answers("heron", second.0, second.1); say("ON: the search window with its results, found \(quick ?? -1) (needs Steady Video Sampling when results have pictures)")
        check("own.on.quit", "Quits", quit()); check("own.on.open", "Opens again", relaunch()); check("own.on.stays", "The choice stays after a restart", savedChoice() == "always", savedChoice())
        check("own.on.picture", "A saved picture of that time comes back", pictureOf("own-on", "own-on")); check("own.off.picture", "And one from the time it was off", pictureOf("own-off", "own-off"))

        guard turn("Off", "off") else { give(5, "the choice could not be switched off again") }
        check("own.back.switched", "Switched off again, shown and saved", true)
        let third = showWindows("again"); _ = page("cobalt", 14); check("own.back.records", "Recording was running all along", foundSoon("cobalt")); let after = report("off again", third)
        check("own.back.none", "OFF AGAIN: nothing new of Recall's windows is saved", after == 0, "\(after.map(String.init) ?? "no answer")")
        let still = ["Storage", "Shortcuts", "Permissions"].compactMap { answers($0, second.0, second.1) }.reduce(0, +); check("own.back.kept", "What was saved while on is still there", still > 0, "\(still)")
        check("own.quit", "Quits", quit()); check("own.open", "Opens again", relaunch()); check("own.again.picture", "A picture from the last part comes back", pictureOf("own-again", "own-again"))

        for (id, args, want) in [("ask", "{\"q\":\"What did the page about a heron say?\"}", "heron"), ("ask.app", "{\"q\":\"What was on the maple page?\",\"app\":\"TextEdit\"}", "maple"), ("ask.nothing", "{\"q\":\"What did the page about a submarine say?\",\"kind\":\"screen\"}", "")] {
            let s = ai("ask", args); say("\(id) full: \(flat(s, 900))"); check(id, "ask answers", s.hasPrefix("ANSWER") && (want.isEmpty || s.lowercased().contains("the \(want) page")), flat(s, 120))
        }
        let lost = all(["heron", "maple", "cobalt"]); check("own.kept", "NOTHING was lost", lost.isEmpty, "missing \(lost)")
        clear(); _ = press("Quit Recall"); wait(40) { !process.isRunning }; say("END good \(good) bad \(bad)"); exit(bad == 0 ? 0 : 1)
    }
}
