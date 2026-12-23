import AppKit
import ApplicationServices
import Foundation
import RecallCore
import RecallKit
import RecallScreen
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
    if marks(in: text).count < 20 {
        say(
            "\(name) picture shows: \(text.split(whereSeparator: \.isNewline).prefix(45).joined(separator: " / ").prefix(700))"
        )
    }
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

func value(_ node: AXUIElement, _ attribute: String) -> CFTypeRef? {
    var found: CFTypeRef?
    let result = AXUIElementCopyAttributeValue(node, attribute as CFString, &found)
    return result == .success ? found : nil
}

func below(_ node: AXUIElement) -> [AXUIElement] {
    value(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
}

func names(_ node: AXUIElement) -> [String] {
    [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute]
        .compactMap { value(node, $0) as? String }.filter { !$0.isEmpty }
}

func frontApp() -> AXUIElement? {
    guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
    let element = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(element, 2)
    return element
}

func closeWelcome(_ name: String, _ allowed: [String]) async throws {
    for turn in 1...8 {
        guard let app = frontApp() else { return }
        let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"
        var waiting = value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        let titles = waiting.map { names($0).first ?? "untitled" }
        var buttons: [(String, AXUIElement)] = []
        var count = 0
        while let node = waiting.popLast(), count < 1_500 {
            count += 1
            let children = below(node)
            if value(node, kAXRoleAttribute) as? String == kAXButtonRole {
                let label = (names(node) + children.flatMap(names)).first ?? ""
                if !label.isEmpty { buttons.append((label, node)) }
            }
            waiting += children
        }
        say(
            "\(name) step \(turn): \(id), windows \(titles), buttons \(buttons.map(\.0).prefix(25))"
        )
        let hit = allowed.lazy.compactMap { wish in buttons.first { $0.0 == wish } }.first
        guard let hit else { return }
        let result = AXUIElementPerformAction(hit.1, kAXPressAction as CFString)
        say("\(name) pressed [\(hit.0)], answer \(result.rawValue)")
        try await Task.sleep(for: .seconds(3))
    }
}

func pickMenu(_ letter: String) -> Bool {
    guard let app = frontApp(), let bar = value(app, kAXMenuBarAttribute),
        CFGetTypeID(bar) == AXUIElementGetTypeID()
    else { return false }
    let menus = below(unsafeDowncast(bar, to: AXUIElement.self))
    for item in menus.flatMap(below).flatMap(below)
    where value(item, kAXMenuItemCmdCharAttribute) as? String == letter
        && value(item, kAXMenuItemCmdModifiersAttribute) as? Int == 0
    {
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
    }
    return false
}

func pasteRows(_ name: String) async throws {
    let rows = (10..<35).map { "MARK\($0)END garden plan and travel notes" }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(rows.joined(separator: "\n"), forType: .string)
    let made = pickMenu("N")
    try await Task.sleep(for: .seconds(3))
    let pasted = pickMenu("V")
    say("\(name): new document \(made), pasted \(pasted)")
    try await Task.sleep(for: .seconds(2))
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

_ = NSApplication.shared
if words[0] == "chat" { ChatWindow.run() }
if words[0].hasPrefix("picture:") {
    try readPicture(words[1], String(words[0].dropFirst(8)))
    exit(0)
}
guard AccessibilityReader.isTrusted else {
    say("\(words[0]): NOT ALLOWED to read windows")
    exit(0)
}
if words[0].hasPrefix("close:") {
    let allowed = words[1].split(separator: ",").map(String.init)
    try await closeWelcome(String(words[0].dropFirst(6)), allowed)
    exit(0)
}
if words[0].hasPrefix("paste:") {
    try await pasteRows(String(words[0].dropFirst(6)))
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
