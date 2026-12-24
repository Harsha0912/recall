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
spin(6)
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

    func reveal(_ e: AXUIElement) {
        var up = element(e, "AXParent")
        while let now = up, role(now) != "AXScrollArea" { up = element(now, "AXParent") }
        guard let up, let area = frame(up) else { return }
        for _ in 0..<60 {
            guard let f = frame(e), f.minY < area.minY + 2 || f.maxY > area.maxY - 2 else { return }
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: center(area), mouseButton: .left)?.post(tap: .cghidEventTap); spin(0.05)
            let turn = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: f.midY > area.midY ? -40 : 40, wheel2: 0, wheel3: 0)
            turn?.location = center(area); turn?.post(tap: .cghidEventTap); spin(0.2)
        }
        say("NOTE still out of view: \(short(e))")
    }
    func tap(_ start: String, _ kinds: Set<String> = ["AXButton", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXSwitch", "AXRadioButton", "AXLink", "AXDisclosureTriangle"]) -> Bool {
        guard let e = byName(start, kinds) else { return false }
        AXUIElementPerformAction(e, "AXScrollToVisible" as CFString); spin(0.3)
        reveal(e)
        return hit(e)
    }
    func flip(_ title: String) -> Bool {
        let boxes = window().map { everyControl($0).filter { ["AXCheckBox", "AXSwitch"].contains(role($0)) } } ?? []
        func titled(_ e: AXUIElement) -> Bool { named(e).hasPrefix(title) || element(e, "AXTitleUIElement").map { words($0).contains { $0.hasPrefix(title) } } == true }
        let label = window().flatMap { find($0) { role($0) == "AXStaticText" && words($0).contains(title) } }.flatMap(frame)
        let beside = label.flatMap { l in boxes.first { frame($0).map { abs($0.midY - l.midY) < 14 } ?? false } }
        guard let e = boxes.first(where: titled) ?? beside else { say("no switch \(title), label \(String(describing: label)), controls \(window().map { everyControl($0).map { short($0) + " \(frame($0) ?? .zero)" } } ?? [])"); return false }
        AXUIElementPerformAction(e, "AXScrollToVisible" as CFString); spin(0.4)
        for _ in 0..<30 {
            guard let w = window().flatMap(frame), let f = frame(e), f.midY > w.maxY - 24 || f.midY < w.minY + 90 else { break }
            let spot = CGPoint(x: w.maxX - 200, y: w.midY)
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: spot, mouseButton: .left)?.post(tap: .cghidEventTap); spin(0.1)
            let turn = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: f.midY > w.midY ? -60 : 60, wheel2: 0, wheel3: 0); turn?.location = spot; turn?.post(tap: .cghidEventTap); spin(0.25)
        }
        guard let f = frame(e) else { return false }
        say("switch \(title) \(f) value \(value(e))"); click(CGPoint(x: f.maxX - min(14, f.width / 2), y: f.midY)); spin(1); say("switch \(title) now \(value(e))"); return true
    }
    func everything() -> String {
        var all: [String] = []
        func walk(_ e: AXUIElement, _ depth: Int) {
            if role(e) == "AXStaticText" || role(e) == "AXHeading" { all += words(e).prefix(1) }
            if role(e) != "AXOutline", depth < 25 { for kid in kids(e) { walk(kid, depth + 1) } }
        }
        if let w = window() { walk(w, 0) }
        return all.joined(separator: " / ")
    }
    func page(_ title: String) -> Bool {
        if !settings() { other(); _ = press("Settings"); wait(8, settingsShown); spin(1) }
        guard let row = window().flatMap({ find($0) { role($0) == "AXOutline" } }).flatMap({ find($0) { words($0).contains(title) } }), let f = frame(row) else { say("no page \(title)"); return false }
        click(center(f)); spin(1); return true
    }
    func ask(_ args: [String]) -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); p.arguments = ["-I", folder + "/../client.py"] + args
        p.standardOutput = pipe; p.standardError = pipe
        guard (try? p.run()) != nil else { return "client did not start" }
        var data = Data(); let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { data = pipe.fileHandleForReading.readDataToEndOfFile(); done.signal() }
        while done.wait(timeout: .now()) == .timedOut { spin(0.1) }
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        say("ASK \(args.first ?? "") -> \(text.prefix(2600))"); return text
    }
    func askLater(_ args: [String]) -> () -> String {
        var text: String?
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); p.arguments = ["-I", folder + "/../client.py"] + args
        p.standardOutput = pipe; p.standardError = pipe; try? p.run()
        DispatchQueue.global().async { let d = pipe.fileHandleForReading.readDataToEndOfFile(); DispatchQueue.main.async { text = String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) } }
        return { wait(170) { text != nil }; say("ASK \(args.first ?? "") -> \((text ?? "nothing").prefix(2600))"); return text ?? "" }
    }
    func pages() {
        for i in 1...4 { tool("/usr/bin/open", ["-e", folder + "/../page-\(i).txt"]); spin(8) }
    }

    if part == "connect" {
        pages()
        other(); check("page.ai", "AI Apps on This Mac opens", page("AI Apps on This Mac")); shoot("page-ai"); say("WORDS \(everything())")
        check("claude.open", "Connect to Claude Code opens the question", tap("Connect to Claude Code") && wait(5) { find(recall) { role($0) == "AXButton" && words($0).contains("Copy Command") } != nil })
        tool("/usr/sbin/screencapture", ["-x", "\(pictures)/\(label)-claude-code.png"])
        clearPasteboard()
        if let b = find(recall, { role($0) == "AXButton" && words($0).contains("Copy Command") }) { _ = hit(b) }
        spin(1); check("claude.copy", "Copy Command copies the setup command", pasteboard().contains("claude mcp add") && pasteboard().contains("Contents/MacOS/recall"), pasteboard())
        _ = page("AI Apps on This Mac")
        _ = tap("Connect to Claude Code"); wait(4) { find(recall) { role($0) == "AXButton" && words($0).contains("Copy Command") } != nil }; clearPasteboard()
        key(53, []); spin(1); check("claude.cancel", "Escape closes it and copies nothing", find(recall) { role($0) == "AXButton" && words($0).contains("Copy Command") } == nil && pasteboard() == "EMPTY", pasteboard())
        _ = page("AI Apps on This Mac")
        clearPasteboard(); if tap("Copy Context for Claude") { spin(3); say("CONTEXT copied \(pasteboard().count) characters: \(pasteboard().prefix(200))"); check("context.copy", "Copy Context for Claude copies something", pasteboard() != "EMPTY") } else { skip("context.copy", "button not found") }
        func apps() -> AXUIElement? { kids(recall, "AXWindows").first { words($0).contains("AI Apps") } }
        _ = page("AI Apps on This Mac")
        check("apps.open", "Manage Codex and Claude Desktop opens the window", tap("Manage Codex") && wait(8) { apps() != nil }); aim = "AI Apps"; spin(2)
        shoot("apps-start"); say("WORDS \(everything())")
        for (name, id) in [("Claude Desktop", "claude"), ("Codex", "codex")] {
            check("\(id).detected", "\(name) is found", text(name) && text("Detected"))
            check("\(id).check", "Check says it can connect", tap("Check \(name)") && wait(15) { byName("Connect \(name)") != nil }, everything()); shoot("\(id)-checked")
            check("\(id).ask", "Connect asks first", tap("Connect \(name)") && wait(4) { text("Connect \(name)?") }, everything()); shoot("\(id)-ask")
            check("\(id).cancel", "Cancel changes nothing", tap("Cancel") && wait(4) { byName("Connect \(name)") != nil } && ask(["entry", id]).contains("no recall"))
            check("\(id).connect", "Connect adds Recall", tap("Connect \(name)") && wait(4) { text("Connect \(name)?") } && tap("Connect") && wait(20) { byName("Disconnect \(name)") != nil }, everything()); shoot("\(id)-connected")
            check("\(id).entry", "The entry is in the app's settings, and the rest is still there", { let s = ask(["entry", id]); return s.contains("recall added") && s.contains("others kept") }())
            check("\(id).question", "The entry works: a question about the made-up pages is answered", ask(["local", id, "train"]).hasPrefix("FOUND"))
            check("\(id).recent", "Check then shows a recent session", tap("Check \(name)") && wait(15) { text("Recent session") }, everything()); shoot("\(id)-recent")
            check("\(id).disconnect", "Disconnect asks, then removes only Recall", tap("Disconnect \(name)") && wait(4) { text("Disconnect \(name)?") } && tap("Disconnect") && wait(20) { byName("Connect \(name)") != nil } && ask(["entry", id]).contains("no recall, others kept"), everything()); shoot("\(id)-removed")
        }
        _ = ask(["break", "claude"])
        check("claude.broken", "Broken settings are left alone and explained", tap("Check Claude Desktop") && wait(15) { text("Unavailable") } && ask(["entry", "claude"]).contains("still broken"), everything()); shoot("claude-broken")
        _ = ask(["own", "claude"])
        check("claude.own", "Someone's own Recall entry is left alone", tap("Check Claude Desktop") && wait(15) { text("Conflict") || text("Managed manually") } && byName("Connect Claude Desktop") == nil, everything()); shoot("claude-own")
        aim = nil
        if let c = apps().flatMap({ element($0, "AXCloseButton") }) { AXUIElementPerformAction(c, "AXPress" as CFString); spin(0.6) }
        _ = page("AI Apps on This Mac")
        check("images.on", "Screen Images for AI Apps turns on", flip("Screen Images for AI Apps") && wait(8) { FileManager.default.fileExists(atPath: folder + "/screen-images.json") }, everything()); spin(1); shoot("page-images")
        _ = tap("Manage Codex"); wait(8) { apps() != nil }; aim = "AI Apps"; spin(2); shoot("apps-images"); audit("apps-images"); say("WORDS \(everything())")
        for app in ["Claude Code", "Codex", "Claude Desktop"] where byName("Set up screen images for \(app)") != nil {
            clearPasteboard()
            check("images.setup.\(app)", "Set Up shows the setup for \(app)", tap("Set up screen images for \(app)") && wait(6) { byName("Copy \(app) Setup") != nil }, everything())
            if byName("Copy \(app) Setup") != nil {
                check("images.copy.\(app)", "Copy copies it", tap("Copy \(app) Setup") && pasteboard() != "EMPTY", pasteboard()); shoot("images-setup-\(app.filter { $0 != " " })")
                check("images.done.\(app)", "Done closes it", tap("Done") && wait(4) { byName("Copy \(app) Setup") == nil })
                check("images.off.\(app)", "Turn Off Images turns it off", tap("Turn off screen images for \(app)") && wait(5) { byName("Set up screen images for \(app)") != nil }, everything())
            }
        }
        aim = nil; if let c = apps().flatMap({ element($0, "AXCloseButton") }) { AXUIElementPerformAction(c, "AXPress" as CFString); spin(0.6) }
        _ = page("AI Apps on This Mac")
        check("images.off", "Screen Images for AI Apps turns off", flip("Screen Images for AI Apps") && wait(8) { !FileManager.default.fileExists(atPath: folder + "/screen-images.json") }); close()
        let held = askLater(["hold"]); spin(4)
        check("quit.close", "Quit & Close AI Connections quits Recall", { other(); return clickMenu("Quit & Close") && wait(25) { !process.isRunning } }())
        check("quit.closed", "and the open AI connection ends", held().contains("ENDED BY RECALL"))
        check("quit.reopen", "Recall starts again", relaunch())
    }

    if part == "remote" {
        func share() -> AXUIElement? { kids(recall, "AXWindows").first { words($0).contains("Share Screen Images") } }
        func openRemote() -> Bool {
            guard page("Cloud AI Apps") else { return false }
            guard tap("Set up Remote MCP") || tap("Manage Remote MCP") else { return false }
            spin(1.5); return true
        }
        let url = "https://test-mac.made-up.ts.net:8443/mcp"
        _ = page("Recording"); _ = flip("Save Screen Video"); spin(1); _ = flip("Steady Video Sampling"); spin(2); if !["Save Screen Video", "Steady Video Sampling"].allSatisfy({ t in window().map { everyControl($0) }?.contains { (named($0).hasPrefix(t) || element($0, "AXTitleUIElement").map { words($0).contains(t) } == true) && value($0) == "1" } == true }) { say("NOTE video or sampling is not on"); shoot("recording-off") }
 shoot("recording"); say("WORDS \(everything())"); close()
        pages()
        check("remote.page", "Cloud AI Apps opens", page("Cloud AI Apps")); shoot("page"); say("WORDS \(everything())")
        check("remote.open", "Set Up opens the Remote MCP page", openRemote() && byName("Check Tailscale") != nil, everything()); shoot("start"); audit("start")
        if text("Access paused") {
            say("SESSION not confirmed, writing the made-up lock check"); _ = ask(["calibrate", folder]); check("remote.session", "Recall starts with a made-up lock check", relaunch()); spin(3); _ = openRemote(); say("WORDS \(everything())")
        }
        check("remote.none", "Without Tailscale it says what to install", tap("Check Tailscale") && wait(12) { text("Install the signed Tailscale app") }, everything()); shoot("no-tailscale")
        _ = ask(["tailscale", "offline"])
        check("remote.offline", "Offline Tailscale is explained", { spin(1); return tap("Check Tailscale") && wait(12) { text("Waiting for Tailscale") } }(), everything())
        _ = ask(["tailscale", "nofunnel"])
        check("remote.nofunnel", "Funnel not allowed is explained", { spin(1); return tap("Check Tailscale") && wait(12) { text("Enable HTTPS and Funnel") } }(), everything())
        _ = ask(["tailscale", "ready"])
        check("remote.check", "Check Tailscale shows the address", { spin(1); return tap("Check Tailscale") && wait(12) { text(url) } }(), everything()); spin(1); shoot("proposed")
        clearPasteboard(); check("remote.url", "Copy URL copies it", tap("Copy URL") && wait(3) { pasteboard() == url }, pasteboard())
        clearPasteboard(); key(8, .maskCommand); spin(0.6); say("Command-C copied \(pasteboard())")
        spin(1); check("remote.noimages", "Pictures can't be included while Screen Images is off", !enabled(byName("Include eligible")))
        check("remote.start", "Start Personal Funnel turns it on", tap("Start Personal Funnel") && wait(30) { byName("Copy Authorization") != nil }, everything()); spin(1); shoot("ready"); audit("ready")
        if byName("Copy Authorization") == nil { say("STOPPED, the start failed"); exit(0) }
        func authorization() -> String { clearPasteboard(); spin(1); _ = tap("Copy Authorization"); wait(4) { pasteboard().hasPrefix("Bearer ") }; return pasteboard() }
        var bearer = authorization(); check("remote.key", "Copy Authorization copies the key", bearer.hasPrefix("Bearer ") && bearer.count == 51, "\(bearer.count) characters"); shoot("key-copied")
        setenv("RC_KEY", bearer, 1)
        check("remote.ask", "A question with the key is answered", ask(["remote", "train"]).hasPrefix("FOUND"))
        check("remote.refuse", "No key, a wrong key, another address and a web page are refused", ask(["refuse"]).contains("ALL REFUSED"))
        check("remote.seen", "The page shows the last setup", wait(5) { text("Last authenticated setup") }, everything())
        check("remote.textonly", "Without pictures there is no picture tool", ask(["tools"]).contains("no picture tool"))
        check("remote.stop", "Stop and Revoke turns it off", { spin(1); return tap("Stop and Revoke") && wait(15) { byName("Check Tailscale") != nil } }(), everything()); shoot("stopped")
        check("remote.dead", "The key stops working and the route is gone", ask(["dead"]).contains("GONE"))
        close()
        _ = page("AI Apps on This Mac"); check("remote.images", "Screen Images for AI Apps turns on", flip("Screen Images for AI Apps") && wait(8) { FileManager.default.fileExists(atPath: folder + "/screen-images.json") }, everything()); spin(1)
        func apps() -> AXUIElement? { kids(recall, "AXWindows").first { words($0).contains("AI Apps") } }
        _ = tap("Manage Codex"); wait(8) { apps() != nil }; aim = "AI Apps"; spin(2); shoot("apps-images"); audit("apps-images"); say("WORDS \(everything())")
        for app in ["Claude Code", "Codex", "Claude Desktop"] where byName("Set up screen images for \(app)") != nil {
            clearPasteboard()
            check("images.setup.\(app)", "Set Up shows the setup for \(app)", tap("Set up screen images for \(app)") && wait(6) { byName("Copy \(app) Setup") != nil }, everything())
            if byName("Copy \(app) Setup") != nil {
                check("images.copy.\(app)", "Copy copies it", tap("Copy \(app) Setup") && pasteboard() != "EMPTY", pasteboard()); shoot("images-setup-\(app.filter { $0 != " " })")
                check("images.done.\(app)", "Done closes it", tap("Done") && wait(4) { byName("Copy \(app) Setup") == nil })
                check("images.off.\(app)", "Turn Off Images turns it off", tap("Turn off screen images for \(app)") && wait(5) { byName("Set up screen images for \(app)") != nil }, everything())
            }
        }
        aim = nil; if let c = apps().flatMap({ element($0, "AXCloseButton") }) { AXUIElementPerformAction(c, "AXPress" as CFString); spin(0.6) }
        close()
        func pair(_ full: Bool) -> Bool {
            guard openRemote() else { return false }
            spin(1); guard tap("Check Tailscale"), wait(12, { text(url) }) else { return false }
            spin(1.2); guard tap("Include eligible") else { say("no picture choice"); return false }
            spin(0.5); if full { guard tap("Allow full images") else { say("no full choice"); return false } }
            shoot(full ? "choices-full" : "choices"); spin(1.2)
            guard tap("Start Personal Funnel"), wait(30, { byName("Copy Authorization") != nil }) else { return false }
            spin(1); bearer = authorization(); setenv("RC_KEY", bearer, 1); return bearer.hasPrefix("Bearer ") && text(full ? "Full saved images" : "Review each image request")
        }
        check("pictures.pair", "Remote MCP starts with pictures, asking each time", pair(false), everything()); shoot("ready-pictures"); close()
        func picture(_ args: [String]) -> () -> String { tool("/usr/bin/open", ["-e", folder + "/../page-2.txt"]); spin(6); tool("/usr/bin/open", ["-e", folder + "/../page-3.txt"]); spin(9); return askLater(args) }
        func noPicture(_ said: String) -> Bool { !said.contains("PICTURE") && said.contains("NO IMAGE") && said.contains("send screen images to AI apps yet") && share() == nil }
        let asked = picture(["picture", pictures + "/../shared-approved.jpg"])(); say("ANSWER \(asked)")
        check("pictures.held", "This version sends no picture, asks nothing and says so", noPicture(asked), asked)
        check("pictures.text", "Text still arrives", ask(["remote", "train"]).hasPrefix("FOUND"))
        check("remote.restart", "After a restart the same key works, without a new setup", relaunch() && { for _ in 0..<12 { if ask(["remote", "train"]).hasPrefix("FOUND") { return true }; spin(3) }; return false }())
        other(); check("remote.pause", "Pausing recording stops remote answers", clickMenu("Pause Recording") && wait(6) { menuSays("Resume Recording") } && ask(["remote", "train"]).contains("REFUSED")); _ = openRemote(); shoot("paused"); say("WORDS \(everything())"); close()
        other(); check("remote.resume", "Resuming brings them back", clickMenu("Resume Recording") && wait(6) { menuSays("Pause Recording") } && { for _ in 0..<8 { if ask(["remote", "train"]).hasPrefix("FOUND") { return true }; spin(2) }; return false }())
        _ = openRemote(); spin(1); check("remote.stop2", "Stop and Revoke again", tap("Stop and Revoke") && wait(15) { byName("Check Tailscale") != nil }, everything()); close()
        check("full.pair", "Remote MCP starts with full pictures", pair(true), everything()); shoot("ready-full"); close()
        let direct = picture(["picture", pictures + "/../shared-full.jpg"])()
        say("ANSWER \(direct)"); check("full.held", "Full access sends no picture either, and says so", noPicture(direct), direct)
        other(); check("remote.quit", "Quitting closes the route", clickMenu("Quit Recall") && wait(25) { !process.isRunning } && ask(["dead"]).contains("GONE"))
        check("remote.reopen", "Recall starts again", relaunch())
    }

    check("alive.\(part)", "Recall is still running or quit when asked", part == "menu" || process.isRunning)
    say("END good \(good) bad \(bad)"); process.terminate(); exit(0)
}
