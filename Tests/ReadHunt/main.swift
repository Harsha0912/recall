import AppKit
import ApplicationServices
import Foundation
import RecallCore
import RecallKit
@testable import RecallScreen
import RecallStorage
import Vision

setvbuf(stdout, nil, _IOLBF, 0)
let words = Array(CommandLine.arguments.dropFirst())

guard ProcessInfo.processInfo.environment["PERF_CLOUD_MAC"] == "1", words.count == 2 else {
    print("This reads the window in front. Run it only on a cloud Mac.")
    exit(3)
}

func say(_ text: String) { print("PERF " + text) }

func marks(in text: String) -> Set<Int> {
    Set((10..<35).filter { text.contains("MARK\($0)END") })
}

func readPicture(_ path: String, _ name: String) throws {
    guard let image = NSImage(contentsOfFile: path),
        let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    else { return say("\(name) picture: could not be opened") }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    let start = ContinuousClock.now
    var before = rusage()
    getrusage(RUSAGE_SELF, &before)
    try VNImageRequestHandler(cgImage: picture).perform([request])
    var after = rusage()
    getrusage(RUSAGE_SELF, &after)
    let wall = Int((ContinuousClock.now - start) / .milliseconds(1))
    let cpu =
        (after.ru_utime.tv_sec - before.ru_utime.tv_sec) * 1_000
        + Int(after.ru_utime.tv_usec - before.ru_utime.tv_usec) / 1_000
    let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        .joined(separator: "\n")
    say(
        "\(name) picture: marks \(marks(in: text).count) of 25, \(text.count) characters,"
            + " \(wall) ms, cpu \(cpu) ms, \(picture.width) x \(picture.height)"
    )
}

func askTheApp(_ name: String) {
    guard let app = NSWorkspace.shared.frontmostApplication else { return }
    let element = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(element, 1)
    func ask(_ node: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(node, attribute as CFString, &value)
        return result == .success ? value : nil
    }
    guard let front = ask(element, kAXFocusedWindowAttribute),
        CFGetTypeID(front) == AXUIElementGetTypeID()
    else { return say("\(name) tree: no window") }
    let start = ContinuousClock.now
    var waiting = [unsafeDowncast(front, to: AXUIElement.self)]
    var roles: [String: Int] = [:]
    var places: [String: Set<Int>] = [:]
    var count = 0
    while let node = waiting.popLast(), count < 8_000,
        ContinuousClock.now - start < .seconds(25)
    {
        count += 1
        let role = ask(node, kAXRoleAttribute) as? String ?? "none"
        roles[role, default: 0] += 1
        for attribute in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
            guard let text = ask(node, attribute) as? String else { continue }
            let found = marks(in: text)
            if !found.isEmpty { places["\(role).\(attribute)", default: []].formUnion(found) }
        }
        waiting += (ask(node, kAXChildrenAttribute) as? [AXUIElement] ?? []).reversed()
    }
    let top = roles.sorted { $0.value > $1.value }.prefix(12).map { "\($0.key) \($0.value)" }
    let spots = places.sorted { $0.value.count > $1.value.count }
        .map { "\($0.key) \($0.value.count)" }
    say("\(name) tree: \(count) parts, \(top.joined(separator: ", "))")
    say("\(name) marks in the app: \(spots.isEmpty ? "none" : spots.joined(separator: ", "))")
}

func press(_ key: CGKeyCode) {
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)
        event?.flags = .maskCommand
        event?.post(tap: .cghidEventTap)
    }
}

@MainActor
func findLater(_ name: String, app: String) async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("find-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()).moments
    let reader = AccessibilityReader(textReuse: IdleTextReuse(secondsSinceInput: { 0 }))
    let pipeline = CapturePipeline(provider: reader, store: store, exclusions: .defaults)
    let keys = CGPreflightPostEventAccess()
    let isTerminal = app == "com.apple.Terminal"
    if keys, name != "Chat" { press(isTerminal ? 119 : 125) }
    try await Task.sleep(for: .seconds(3))
    var times: [Int] = []
    var elsewhere = 0
    for _ in 0..<8 {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"
        guard front == app else {
            elsewhere += 1
            try await Task.sleep(for: .seconds(2))
            continue
        }
        let start = ContinuousClock.now
        _ = try pipeline.captureOnce()
        times.append(Int((ContinuousClock.now - start) / .milliseconds(1)))
        try await Task.sleep(for: .seconds(2))
    }
    try await Task.sleep(for: .seconds(60))
    let bottom = try store.search("zinniabottom").count
    let top = try store.search("zinniatop").count
    let saved = try store.recentMoments(from: .distantPast, to: .distantFuture, limit: 100)
    let leaks = saved.filter { $0.text.contains("Tulip") }.count
    let masks = saved.reduce(0) { $0 + $1.text.components(separatedBy: "[REDACTED:").count - 1 }
    say(
        "\(name): bottom word found \(bottom > 0), top word found \(top > 0),"
            + " moments \(saved.count), characters \(saved.reduce(0) { $0 + $1.text.count }),"
            + " password in \(leaks) moments, masked \(masks) times, reads \(times) ms,"
            + " other app in front \(elsewhere) times, keys \(keys)"
    )
    for text in saved.prefix(1).map(\.text) {
        let rows = text.split(whereSeparator: \.isNewline)
        say("\(name) first: \(rows.first?.prefix(80) ?? "") last: \(rows.last?.prefix(80) ?? "")")
    }
}

func value(_ node: AXUIElement, _ attribute: String) -> CFTypeRef? {
    var found: CFTypeRef?
    let result = AXUIElementCopyAttributeValue(node, attribute as CFString, &found)
    return result == .success ? found : nil
}

func text(_ node: AXUIElement, _ attribute: String) -> String {
    let found = value(node, attribute)
    let read = found as? String ?? (found as? URL)?.absoluteString ?? ""
    return String(read.prefix(70))
}

func browserParts(_ name: String) {
    guard let app = NSWorkspace.shared.frontmostApplication else { return }
    let element = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(element, 1)
    let windows = value(element, kAXWindowsAttribute) as? [AXUIElement] ?? []
    say("\(name): \(windows.count) windows")
    for (index, window) in windows.enumerated() {
        var waiting = [(window, 0)]
        var count = 0
        while let (node, depth) = waiting.popLast(), count < 400 {
            count += 1
            let role = text(node, kAXRoleAttribute)
            let classes = value(node, "AXDOMClassList") as? [String] ?? []
            let names = [
                kAXSubroleAttribute, "AXDOMIdentifier", kAXTitleAttribute,
                kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXValueAttribute,
                kAXURLAttribute, "AXLanguage", "AXPopupValue", "AXRoleDescription",
                kAXHelpAttribute,
            ]
            let popup = value(node, "AXHasPopup") as? Bool ?? false
            let facts = names.compactMap { attribute in
                let found = text(node, attribute)
                return found.isEmpty ? nil : "\(attribute.dropFirst(2))=[\(found)]"
            }
            let line = facts.joined(separator: " ")
            say("PART \(index) \(depth) \(role) \(line) classes \(classes) popup \(popup)")
            guard role != "AXWebArea" else { continue }
            let children = value(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
            waiting += children.reversed().map { ($0, depth + 1) }
        }
    }
}

func menuItems(_ name: String) {
    guard let app = NSWorkspace.shared.frontmostApplication else { return }
    let start = ContinuousClock.now
    let element = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(element, 1)
    guard let bar = value(element, kAXMenuBarAttribute),
        CFGetTypeID(bar) == AXUIElementGetTypeID()
    else { return say("\(name): no menu bar") }
    let root = unsafeDowncast(bar, to: AXUIElement.self)
    let menus = value(root, kAXChildrenAttribute) as? [AXUIElement] ?? []
    for menu in menus.prefix(4) {
        let lists = value(menu, kAXChildrenAttribute) as? [AXUIElement] ?? []
        let items = lists.flatMap { value($0, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
        for item in items {
            let letter = text(item, kAXMenuItemCmdCharAttribute)
            let title = text(item, kAXTitleAttribute)
            guard !title.isEmpty else { continue }
            let extra = value(item, kAXMenuItemCmdModifiersAttribute) as? Int ?? -1
            let on = value(item, kAXEnabledAttribute) as? Bool ?? false
            let mark = text(item, kAXIdentifierAttribute)
            say("MENU \(text(menu, kAXTitleAttribute)) [\(title)] \(letter) \(extra) \(on) \(mark)")
        }
    }
    say("\(name): menus \(menus.count), \((ContinuousClock.now - start) / .milliseconds(1)) ms")
}

func watchBrowser(_ name: String) {
    let start = ContinuousClock.now
    var last: [String] = []
    while ContinuousClock.now - start < .seconds(12) {
        let apps = NSRunningApplication.runningApplications(
            withBundleIdentifier: "org.mozilla.firefox"
        )
        var seen: [String] = []
        for app in apps {
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.25)
            for window in value(element, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
                let title = value(window, kAXTitleAttribute) as? String
                let page = BrowserURLReader().page(in: AXElementNode(element: window))
                let parts = (value(window, kAXChildrenAttribute) as? [AXUIElement])?.count ?? -1
                seen.append("[\(title ?? "no title")] \(parts) parts, \(page)")
            }
        }
        if seen != last {
            let time = Int((ContinuousClock.now - start) / .milliseconds(1))
            say("\(name): \(time) ms \(seen)")
            last = seen
        }
        usleep(15_000)
    }
}

func askBrowser(_ name: String, _ way: String) throws {
    if way == "parts" { return browserParts(name) }
    if way == "menu" { return menuItems(name) }
    if way == "watch" { return watchBrowser(name) }
    guard let app = NSWorkspace.shared.frontmostApplication else { return say("\(name): no app") }
    let front = app.bundleIdentifier ?? "none"
    let element = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(element, 1)
    func ask(_ node: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(node, attribute as CFString, &value)
        return result == .success ? value : nil
    }
    if way == "role" {
        let role = ask(element, kAXRoleAttribute) as? String ?? "none"
        return say("\(name): asked \(front) for its role, answer \(role)")
    }
    if way == "manual" || way == "enhanced" || way == "off" {
        let attribute = way == "manual" ? "AXManualAccessibility" : "AXEnhancedUserInterface"
        let on: CFBoolean = way == "off" ? kCFBooleanFalse : kCFBooleanTrue
        let result = AXUIElementSetAttributeValue(element, attribute as CFString, on)
        return say(
            "\(name): asked \(front) \(attribute) \(way != "off"), answer \(result.rawValue)"
        )
    }
    if way == "recall" {
        let start = ContinuousClock.now
        let reader = AccessibilityReader(textReuse: IdleTextReuse(secondsSinceInput: { 0 }))
        guard let read = try reader.snapshot() else { return say("\(name): Recall got no window") }
        let time = Int((ContinuousClock.now - start) / .milliseconds(1))
        let reason = ScreenPrivacy.reason(
            bundleID: read.bundleID,
            windowTitle: read.windowTitle,
            url: read.url,
            exclusions: .defaults,
            isBrowser: read.isBrowser
        )
        let left = reason.map { "\($0)" } ?? "none"
        let check = AccessibilityFrontWindowCheck(exclusions: .defaults)
        let windows = OnScreenWindow.all()
        let own = ProcessInfo.processInfo.processIdentifier
        let listed = FrontWindowJudge.frontWindow(in: windows, ownProcessID: own)
        let video = FrontWindowJudge.verdict(
            windows: windows,
            ownProcessID: own,
            filter: nil,
            exclusions: .defaults,
            unreadAddress: .leaveOut,
            app: { AccessibilityFrontWindowCheck.app(processID: $0) },
            read: check.read(_:window:)
        )
        say("\(name): window list title [\(listed?.title ?? "none")], video \(video)")
        return say(
            "\(name): Recall in \(front): marks \(marks(in: read.text).count), browser"
                + " \(read.isBrowser.map { "\($0)" } ?? "unknown"), address \(read.url ?? "none"),"
                + " title [\(read.windowTitle)], left out because \(left), \(time) ms"
        )
    }
    guard let window = ask(element, kAXFocusedWindowAttribute),
        CFGetTypeID(window) == AXUIElementGetTypeID()
    else { return say("\(name): \(front) shares no window") }
    let root = unsafeDowncast(window, to: AXUIElement.self)
    let title = ask(root, kAXTitleAttribute) as? String ?? "none"
    let document = ask(root, kAXDocumentAttribute) as? String ?? "none"
    var waiting = [root]
    var count = 0
    var found: Set<Int> = []
    var areas: [String] = []
    var fields: [String] = []
    while let node = waiting.popLast(), count < 5_000 {
        count += 1
        let role = ask(node, kAXRoleAttribute) as? String ?? "none"
        let value = ask(node, kAXValueAttribute) as? String ?? ""
        found.formUnion(marks(in: value))
        if role == "AXWebArea" {
            let url = ask(node, kAXURLAttribute)
            areas.append((url as? URL)?.absoluteString ?? url as? String ?? "no address")
        }
        if role == "AXTextField" || role == "AXComboBox" {
            let label = ask(node, kAXDescriptionAttribute) as? String ?? ""
            let named = ask(node, kAXTitleAttribute) as? String ?? ""
            fields.append("\(role) label [\(label)] title [\(named)] value [\(value.prefix(80))]")
        }
        waiting += (ask(node, kAXChildrenAttribute) as? [AXUIElement] ?? []).reversed()
    }
    say(
        "\(name): \(front) shares \(count) parts, marks \(found.count), title [\(title)],"
            + " document \(document),"
            + " pages \(areas), fields \(fields)"
    )
}

_ = NSApplication.shared
if words[0] == "chat" { ChatWindow.run() }
if words[0].hasPrefix("web:") {
    try askBrowser(String(words[0].dropFirst(4)), words[1])
    exit(0)
}
if words[0].hasPrefix("picture:") {
    try readPicture(words[1], String(words[0].dropFirst(8)))
    exit(0)
}
guard AccessibilityReader.isTrusted else {
    say("\(words[0]): NOT ALLOWED to read windows")
    exit(0)
}
if words[0].hasPrefix("find:") {
    try await findLater(String(words[0].dropFirst(5)), app: words[1])
    exit(0)
}
let expected = words[1]
let reader = AccessibilityReader()
let begin = ContinuousClock.now
for second in [2, 5, 10, 20] {
    let wait = Duration.seconds(second) - (ContinuousClock.now - begin)
    if wait > .zero { try await Task.sleep(for: wait) }
    let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"
    guard front == expected else {
        say("\(words[0]) at \(second) s: another app is in front: \(front)")
        continue
    }
    let start = ContinuousClock.now
    let read = try reader.snapshot()
    let time = Int((ContinuousClock.now - start) / .milliseconds(1))
    let text = read?.text ?? ""
    let found = marks(in: text)
    let missing = (10..<35).filter { !found.contains($0) }
    let rows = text.split(whereSeparator: \.isNewline).count
    say(
        "\(words[0]) at \(second) s: marks \(found.count) of 25, missing \(missing.prefix(6)),"
            + " \(text.count) characters, \(rows) rows, \(time) ms,"
            + " title \(read?.windowTitle.isEmpty == false), address \(read?.url != nil)"
    )
    if second == 20 {
        for row in text.split(whereSeparator: \.isNewline).prefix(12) {
            say("  | \(row.prefix(110))")
        }
    }
}
askTheApp(words[0])
