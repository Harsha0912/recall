import AppKit
import ApplicationServices

setbuf(stdout, nil)
guard ProcessInfo.processInfo.environment["RECALL_CLOUD_JOB"] == "1" else {
    print("Only for cloud Macs. Nothing was opened.")
    exit(3)
}
let arguments = CommandLine.arguments
guard arguments.count >= 3, let pid = Int32(arguments[2]) else { exit(2) }
let recall = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(recall, 3)
let source = CGEventSource(stateID: .hidSystemState)

func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var found: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &found) == .success
        ? found : nil
}

func text(_ element: AXUIElement, _ name: String) -> String {
    value(element, name) as? String ?? ""
}

func children(_ element: AXUIElement, _ name: String = "AXChildren") -> [AXUIElement] {
    value(element, name) as? [AXUIElement] ?? []
}

func every(_ yes: (AXUIElement) -> Bool, first: Bool = false) -> [AXUIElement] {
    var queue = children(recall, "AXWindows")
    var found: [AXUIElement] = []
    var index = 0
    while index < queue.count, index < 2_500 {
        if yes(queue[index]) {
            found.append(queue[index])
            if first { return found }
        }
        queue += children(queue[index])
        index += 1
    }
    return found
}

func named(_ identifier: String) -> AXUIElement? {
    every({ text($0, "AXIdentifier") == identifier }, first: true).first
}

func rest(_ seconds: Double) { usleep(UInt32(seconds * 1_000_000)) }

func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
        event?.flags = flags
        event?.post(tap: .cghidEventTap)
        rest(0.015)
    }
}

func type(_ words: String) {
    for letter in words {
        let units = Array(String(letter).utf16)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
            event?.flags = []
            event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            event?.post(tap: .cghidEventTap)
        }
        rest(0.06)
    }
}

struct Shown: Equatable {
    var rows: [String] = []
    var said: [String] = []
    var busy = false
}

func look() -> Shown {
    var shown = Shown()
    if let list = named("recall.search.results") {
        for row in children(list) where text(row, "AXIdentifier").hasPrefix("recall.search.row.") {
            let label = text(row, "AXDescription")
            shown.rows.append(label.isEmpty ? text(row, "AXTitle") : label)
        }
    }
    for element in every({ ["AXStaticText", "AXProgressIndicator", "AXBusyIndicator"].contains(text($0, "AXRole")) }) {
        let words = [text(element, "AXValue"), text(element, "AXDescription"), text(element, "AXTitle")]
            .first { !$0.isEmpty } ?? ""
        if words == "Searching history" { shown.busy = true }
        if !words.isEmpty, shown.said.count < 14 { shown.said.append(String(words.prefix(160))) }
    }
    return shown
}

func report(_ fields: [String: Any]) {
    let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
    print("JSON " + String(decoding: data ?? Data("{}".utf8), as: UTF8.self))
}

func describe(_ shown: Shown) -> [String: Any] {
    ["count": shown.rows.count, "rows": Array(shown.rows.prefix(12)), "said": shown.said, "busy": shown.busy]
}

func extras() -> AXUIElement? {
    guard let bar = value(recall, "AXExtrasMenuBar"), CFGetTypeID(bar) == AXUIElementGetTypeID()
    else { return nil }
    return children(bar as! AXUIElement).first
}

func choose(_ title: String) -> Bool {
    guard let item = extras() else { return false }
    DispatchQueue.global().async { AXUIElementPerformAction(item, "AXPress" as CFString) }
    var rows: [AXUIElement] = []
    for _ in 0..<25 where rows.isEmpty {
        rest(0.2)
        rows = children(item).first.map { children($0) } ?? []
    }
    rest(0.3)
    guard let row = rows.first(where: { text($0, "AXTitle").hasPrefix(title) }) else {
        key(53)
        return false
    }
    return AXUIElementPerformAction(row, "AXPress" as CFString) == .success
}

func middle(_ element: AXUIElement) -> CGPoint? {
    var point = CGPoint.zero
    var size = CGSize.zero
    guard let place = value(element, "AXPosition"), let extent = value(element, "AXSize"),
        AXValueGetValue(place as! AXValue, .cgPoint, &point),
        AXValueGetValue(extent as! AXValue, .cgSize, &size), size.width > 0
    else { return nil }
    return CGPoint(x: point.x + size.width / 2, y: point.y + size.height / 2)
}

func click(_ point: CGPoint) {
    for kind in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        rest(0.06)
    }
}

func clickMenu(_ title: String) -> Bool {
    guard let item = extras(), let place = middle(item) else { return false }
    click(place)
    for _ in 0..<30 {
        rest(0.1)
        let rows = children(item).first.map { children($0) } ?? []
        if let row = rows.first(where: { text($0, "AXTitle").hasPrefix(title) }),
            let target = middle(row), target.y > 5
        {
            rest(0.3)
            click(target)
            return true
        }
    }
    key(53)
    return false
}

func appeared(_ seconds: Double) -> Bool {
    for _ in 0..<Int(seconds / 0.05) {
        if named("recall.search.query") != nil { return true }
        rest(0.05)
    }
    return false
}

func hasKeyboard() -> Bool {
    guard let focused = value(recall, "AXFocusedUIElement"),
        CFGetTypeID(focused) == AXUIElementGetTypeID()
    else { return false }
    return text(focused as! AXUIElement, "AXIdentifier") == "recall.search.query"
}

func openSearch() -> [String: Any] {
    let began = DispatchTime.now().uptimeNanoseconds
    var how = "already open"
    if named("recall.search.query") == nil {
        how = "menu click"
        if !clickMenu("Search Recall") || !appeared(4) {
            how = "Option-F"
            key(3, .maskAlternate)
            if !appeared(4) {
                how = "menu press"
                _ = choose("Search Recall")
                _ = appeared(4)
            }
        }
    }
    let took = Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6
    return [
        "open": named("recall.search.query") != nil, "how": how, "ms": Int(took),
        "keyboard": hasKeyboard(),
        "front": NSWorkspace.shared.frontmostApplication?.localizedName ?? "none",
    ]
}

func ask(_ words: String, pasting: Bool, limit: Double) {
    let opened = openSearch()
    guard opened["open"] as? Bool == true, let field = named("recall.search.query") else {
        return report(["error": "search did not open"])
    }
    if !hasKeyboard(), let place = middle(field) { click(place) }
    rest(0.2)
    func clear() {
        key(0, .maskCommand)
        key(51)
        rest(0.6)
    }
    clear()
    var before = look()
    var way = pasting ? "paste" : "keys"
    if pasting {
        key(9, .maskCommand)
    } else {
        type(words)
        rest(0.02)
        if text(field, "AXValue") != words {
            way = "pasted, keys gave \(text(field, "AXValue").count) letters"
            clear()
            before = look()
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(words, forType: .string)
            key(9, .maskCommand)
        }
    }
    let began = DispatchTime.now().uptimeNanoseconds
    func passed() -> Double { Double(DispatchTime.now().uptimeNanoseconds - began) / 1e9 }
    var last = look()
    var changed: Double?
    var settled = passed()
    if last != before { changed = settled }
    var steps: [[String: Any]] = []
    func note(_ shown: Shown) {
        steps.append([
            "ms": Int(passed() * 1000), "busy": shown.busy, "count": shown.rows.count,
            "rows": shown.rows.prefix(5).map { String($0.prefix(110)) }, "said": Array(shown.said.prefix(4)),
        ])
    }
    note(last)
    while passed() < limit {
        rest(0.04)
        let now = look()
        if now != last {
            last = now
            settled = passed()
            note(now)
            changed = changed ?? settled
        }
        let hit = now.rows.contains { $0.lowercased().contains(words) }
        if !now.busy, passed() - settled > (hit ? 1.2 : now.rows.isEmpty ? 12 : 4) { break }
    }
    var fields = describe(last)
    fields["typed"] = text(field, "AXValue").count
    fields["same"] = pasting || text(field, "AXValue") == words
    fields["way"] = way
    fields["steps"] = steps
    fields["how"] = opened["how"]
    fields["first_ms"] = Int((changed ?? -0.001) * 1000)
    fields["done_ms"] = Int(settled * 1000)
    fields["timed_out"] = passed() >= limit
    report(fields)
}

func period(_ name: String) {
    guard let button = named("recall.search.period") else { return report(["error": "no time menu"]) }
    DispatchQueue.global().async { AXUIElementPerformAction(button, "AXPress" as CFString) }
    var item: AXUIElement?
    for _ in 0..<25 where item == nil {
        rest(0.2)
        let menus = children(button) + children(recall)
        for menu in menus where item == nil && text(menu, "AXRole") == "AXMenu" {
            item = children(menu).first { text($0, "AXTitle") == name }
        }
        if item == nil {
            item = every({ text($0, "AXRole") == "AXMenuItem" && text($0, "AXTitle") == name }, first: true).first
        }
    }
    guard let item else {
        key(53)
        return report(["error": "no choice called \(name)"])
    }
    let done = AXUIElementPerformAction(item, "AXPress" as CFString) == .success
    rest(1.5)
    var fields = describe(look())
    fields["chose"] = done
    fields["label"] = named("recall.search.period").map { text($0, "AXDescription") } ?? ""
    report(fields)
}

func press(_ title: String) {
    let button = every(
        { text($0, "AXRole") == "AXButton" && [text($0, "AXTitle"), text($0, "AXDescription")].contains(title) },
        first: true
    ).first
    let done = button.map { AXUIElementPerformAction($0, "AXPress" as CFString) == .success } ?? false
    rest(1.5)
    var fields = describe(look())
    fields["pressed"] = done
    report(fields)
}

switch arguments[1] {
case "access":
    print("ACCESS accessibility \(AXIsProcessTrusted()) post \(CGPreflightPostEventAccess()) screen \(CGPreflightScreenCaptureAccess())")
case "open":
    report(openSearch())
case "look":
    report(describe(look()))
case "type":
    ask(arguments[3], pasting: false, limit: Double(arguments[4]) ?? 10)
case "paste":
    ask("", pasting: true, limit: Double(arguments[3]) ?? 60)
case "period":
    period(arguments[3])
case "press":
    press(arguments[3])
case "key":
    key(CGKeyCode(arguments[3]) ?? 53)
    rest(1.5)
    report(describe(look()))
default:
    exit(2)
}
