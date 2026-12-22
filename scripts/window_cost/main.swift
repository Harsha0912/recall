import AppKit
import ApplicationServices
import Darwin

func say(_ text: String) {
    print("COST \(text)")
    fflush(stdout)
}

func f(_ value: Double, _ places: Int = 2) -> String { String(format: "%.\(places)f", value) }

func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

struct Usage {
    var cpu = 0.0
    var footprint = 0.0
    var wakeups = 0.0
}

let timebase: Double = {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    return Double(info.numer) / Double(info.denom) / 1e6
}()

func usage(_ pid: pid_t) -> Usage {
    var info = rusage_info_v4()
    let status = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
        }
    }
    guard status == 0 else { return Usage() }
    return Usage(
        cpu: Double(info.ri_user_time + info.ri_system_time) * timebase,
        footprint: Double(info.ri_phys_footprint) / 1_048_576,
        wakeups: Double(info.ri_pkg_idle_wkups + info.ri_interrupt_wkups)
    )
}

func table() -> [(pid: pid_t, parent: pid_t, cpu: Double, rss: Double, name: String)] {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/ps")
    task.arguments = ["-axo", "pid=,ppid=,time=,rss=,comm="]
    let pipe = Pipe()
    task.standardOutput = pipe
    try? task.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
        let parts = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
        guard parts.count == 5, let pid = pid_t(parts[0]), let parent = pid_t(parts[1]) else {
            return nil
        }
        let seconds = parts[2].split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
        return (
            pid, parent, seconds * 1000, (Double(parts[3]) ?? 0) / 1024,
            URL(fileURLWithPath: String(parts[4])).lastPathComponent
        )
    }
}

func children(of pid: pid_t) -> [pid_t] {
    let all = table()
    var found: [pid_t] = []
    var next = [pid]
    while let parent = next.popLast() {
        let direct = all.filter { $0.parent == parent && $0.name != "ps" }.map(\.pid)
        found += direct
        next += direct
    }
    return found
}

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success
        ? value : nil
}

func elements(_ element: AXUIElement, _ name: String = kAXChildrenAttribute) -> [AXUIElement] {
    attribute(element, name) as? [AXUIElement] ?? []
}

func text(_ element: AXUIElement) -> [String] {
    [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute].compactMap {
        attribute(element, $0) as? String
    }.filter { !$0.isEmpty }
}

func search(
    _ root: AXUIElement,
    depth: Int = 0,
    _ matches: (AXUIElement) -> Bool
) -> AXUIElement? {
    if matches(root) { return root }
    guard depth < 14 else { return nil }
    for child in elements(root) {
        if let found = search(child, depth: depth + 1, matches) { return found }
    }
    return nil
}

func dump(_ root: AXUIElement, depth: Int = 0, limit: inout Int) {
    guard limit > 0, depth < 14 else { return }
    limit -= 1
    let role = attribute(root, kAXRoleAttribute) as? String ?? "?"
    say("tree \(String(repeating: ".", count: depth))\(role) \(text(root).map { $0.prefix(50) })")
    for child in elements(root) { dump(child, depth: depth + 1, limit: &limit) }
}

func shown(_ pid: pid_t) -> [(name: String, layer: Int, width: Double, height: Double)] {
    let list =
        CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        ?? []
    return list.compactMap { entry in
        guard entry[kCGWindowOwnerPID as String] as? pid_t == pid else { return nil }
        let bounds = entry[kCGWindowBounds as String] as? [String: Double] ?? [:]
        return (
            entry[kCGWindowName as String] as? String ?? "", entry["kCGWindowLayer"] as? Int ?? 0,
            bounds["Width"] ?? 0, bounds["Height"] ?? 0
        )
    }
}

func wait(_ limit: Double, every pause: useconds_t = 2_000, _ done: () -> Bool) -> Double? {
    let start = now()
    while now() - start < limit * 1000 {
        if done() { return now() - start }
        usleep(pause)
    }
    return nil
}

final class Copy {
    let process = Process()
    let folder: URL
    let started: Double
    var pid: pid_t { process.processIdentifier }
    var app: AXUIElement { AXUIElementCreateApplication(pid) }

    init(app: String, folder: URL, service: String, models: String) throws {
        self.folder = folder
        process.executableURL = URL(fileURLWithPath: app + "/Contents/MacOS/RecallApp")
        var environment = ProcessInfo.processInfo.environment
        environment["RECALL_DATA_DIR"] = folder.path
        environment["RECALL_KEYCHAIN_SERVICE"] = service
        environment["RECALL_MODELS_DIR"] = models
        environment["RECALL_TEST_HOOKS"] = "1"
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        started = now()
        try process.run()
    }

    var item: AXUIElement? {
        guard let bar = attribute(app, "AXExtrasMenuBar"),
            CFGetTypeID(bar) == AXUIElementGetTypeID()
        else { return nil }
        return elements(unsafeBitCast(bar, to: AXUIElement.self)).first
    }

    func status() -> [String: Any] {
        let file = folder.appendingPathComponent("app-status.json")
        guard let data = try? Data(contentsOf: file),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return object
    }

    func family() -> [pid_t] { [pid] + children(of: pid) }

    func quit() {
        process.terminate()
        _ = wait(12, every: 50_000) { !process.isRunning }
        if process.isRunning { kill(pid, SIGKILL) }
        process.waitUntilExit()
    }

    func menuItem(_ title: String) -> AXUIElement? {
        guard let item, let menu = elements(item).first else { return nil }
        return elements(menu).first { text($0).contains { $0.hasPrefix(title) } }
    }

    var window: AXUIElement? { elements(app, kAXWindowsAttribute).first }

    func heading(_ name: String) -> Bool {
        guard let window else { return false }
        return search(window) {
            let role = attribute($0, kAXRoleAttribute) as? String
            return role != kAXRowRole && role == "AXHeading" && text($0).contains(name)
        } != nil
    }
}

func cost(_ copy: Copy, _ label: String, seconds: Double) {
    let family = copy.family()
    let before = family.map(usage)
    let old = Dictionary(uniqueKeysWithValues: table().map { ($0.pid, $0.cpu) })
    let start = now()
    usleep(useconds_t(seconds * 1e6))
    let wall = now() - start
    let after = family.map(usage)
    let current = table()
    var other: [String: Double] = [:]
    for row in current where !family.contains(row.pid) {
        let moved = row.cpu - (old[row.pid] ?? row.cpu)
        if moved > 0 { other[row.name, default: 0] += moved }
    }
    func percent(_ value: Double) -> String { f(value / wall * 100, 3) }
    let helpers = zip(before, after).dropFirst().reduce(0.0) { $0 + $1.1.cpu - $1.0.cpu }
    let server = current.first { $0.name == "WindowServer" }
    let top = other.filter { $0.key != "WindowServer" }.sorted { $0.value > $1.value }.prefix(7)
        .map { "\($0.key.replacingOccurrences(of: " ", with: "_"))=\(percent($0.value))" }
    say(
        "idle \(label) app \(percent(after[0].cpu - before[0].cpu)) helpers \(percent(helpers)) "
            + "WindowServer \(percent(other["WindowServer"] ?? 0)) "
            + "wakeups_s \(f((after[0].wakeups - before[0].wakeups) / wall * 1000, 1)) "
            + "app_MB \(f(after[0].footprint, 1)) "
            + "helpers_MB \(f(after.dropFirst().reduce(0) { $0 + $1.footprint }, 1)) "
            + "WindowServer_MB \(f(server?.rss ?? 0, 1)) other \(top.joined(separator: " "))"
    )
}

func work(_ copy: Copy, _ label: String, settle: Double = 1, _ change: () -> Double?) {
    let before = usage(copy.pid)
    let server = table().first { $0.name == "WindowServer" }?.cpu ?? 0
    let took = change()
    usleep(useconds_t(settle * 1e6))
    let after = usage(copy.pid)
    let later = table().first { $0.name == "WindowServer" }?.cpu ?? 0
    say(
        "act \(label) ms \(took.map { f($0, 1) } ?? "never") app_cpu_ms \(f(after.cpu - before.cpu, 1)) "
            + "WindowServer_cpu_ms \(f(later - server, 0)) app_MB \(f(after.footprint, 1))"
    )
}

func openMenu(_ copy: Copy) {
    guard let item = copy.item else { return say("act menu item missing") }
    work(copy, "menu") {
        DispatchQueue.global().async {
            _ = AXUIElementPerformAction(item, kAXPressAction as CFString)
        }
        return wait(8) { shown(copy.pid).contains { $0.layer >= 100 && $0.height > 60 } }
    }
    if let menu = elements(item).first {
        _ = AXUIElementPerformAction(menu, kAXCancelAction as CFString)
    }
    _ = wait(5) { shown(copy.pid).isEmpty }
    usleep(300_000)
}

func openSettings(_ copy: Copy, _ label: String) -> Bool {
    guard let settings = copy.menuItem("Settings") else {
        say("act settings item missing")
        return false
    }
    work(copy, label) {
        _ = AXUIElementPerformAction(settings, kAXPressAction as CFString)
        return wait(8) { shown(copy.pid).contains { $0.height > 300 } }
    }
    return true
}

func pages(_ copy: Copy, idle: Double) {
    guard let window = copy.window,
        let outline = search(window, { attribute($0, kAXRoleAttribute) as? String == "AXOutline" }),
        let heading = search(window, { attribute($0, kAXRoleAttribute) as? String == "AXHeading" })
    else { return say("act pages missing") }
    for row in elements(outline, kAXRowsAttribute) {
        guard let label = search(row, { !text($0).isEmpty }).flatMap({ text($0).first }) else {
            continue
        }
        let name = label.replacingOccurrences(of: " ", with: "_")
        if idle == 0 {
            guard !text(heading).contains(label) else { continue }
            work(copy, "page:\(name)") {
                AXUIElementSetAttributeValue(
                    outline,
                    kAXSelectedRowsAttribute as CFString,
                    [row] as CFArray
                )
                return wait(5, every: 1_000) { text(heading).contains(label) }
            }
        } else {
            AXUIElementSetAttributeValue(
                outline,
                kAXSelectedRowsAttribute as CFString,
                [row] as CFArray
            )
            sleep(2)
            cost(copy, "page:\(name)", seconds: idle)
        }
    }
}

func closeWindow(_ copy: Copy) {
    guard let window = copy.window,
        let button = search(window, { text($0).contains("Close Quick Search") })
    else { return say("act close missing") }
    _ = AXUIElementPerformAction(button, kAXPressAction as CFString)
    let gone = wait(5) { shown(copy.pid).isEmpty }
    say("act close ms \(gone.map { f($0, 1) } ?? "never")")
}

func safari() -> NSRunningApplication? {
    NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").first
}

func safariFocus() -> String {
    guard let safari = safari() else { return "no Safari" }
    let app = AXUIElementCreateApplication(safari.processIdentifier)
    guard let focused = attribute(app, kAXFocusedUIElementAttribute),
        CFGetTypeID(focused) == AXUIElementGetTypeID()
    else { return "active \(safari.isActive) focus none" }
    let element = unsafeBitCast(focused, to: AXUIElement.self)
    let role = attribute(element, kAXRoleAttribute) as? String ?? "?"
    let names = shown(safari.processIdentifier).filter { $0.layer == 0 }.map(\.name)
    return "active \(safari.isActive) focus \(role) windows \(names)"
}

func run(_ tool: String, _ arguments: [String], _ extra: [String: String] = [:]) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.environment = ProcessInfo.processInfo.environment.merging(extra) { $1 }
    process.standardOutput = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return -1 }
    process.waitUntilExit()
    return process.terminationStatus
}

func clickLowerPage() {
    guard let safari = safari(),
        let window = shownBounds(safari.processIdentifier)
    else { return say("click no window") }
    let point = CGPoint(x: window.midX, y: window.maxY - 40)
    for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        CGEvent(
            mouseEventSource: nil,
            mouseType: type,
            mouseCursorPosition: point,
            mouseButton: .left
        )?
        .post(tap: .cghidEventTap)
        usleep(80_000)
    }
}

func shownBounds(_ pid: pid_t) -> CGRect? {
    let list =
        CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        ?? []
    let window = list.first {
        $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0["kCGWindowLayer"] as? Int == 0
    }
    return window.flatMap { $0[kCGWindowBounds as String] as? NSDictionary }
        .flatMap { CGRect(dictionaryRepresentation: $0) }
}

func compareBrowser(_ copy: Copy) {
    let plain = folder.appendingPathComponent("plain.html")
    let box = folder.appendingPathComponent("box.html")
    try? "<!doctype html><title>Plain page</title><p>Nothing here</p>"
        .write(to: plain, atomically: true, encoding: .utf8)
    try?
        ("<!doctype html><title>Plain box</title><input type=search id=q>"
        + "<script>document.getElementById('q').focus()</script>")
        .write(to: box, atomically: true, encoding: .utf8)
    let recall = [
        "RECALL_DATA_DIR": folder.path, "RECALL_KEYCHAIN_SERVICE": arguments[4],
        "RECALL_MODELS_DIR": arguments[5],
    ]
    let kinds = ["plain", "box", "recall", "recall-clicked-away"]
    for (round, order) in [kinds, Array(kinds.reversed())].enumerated() {
        for kind in order {
            let status =
                kind.hasPrefix("recall")
                ? run(arguments[2] + "/Contents/MacOS/recall", ["ui"], recall)
                : run("/usr/bin/open", ["-a", "Safari", (kind == "plain" ? plain : box).path])
            sleep(12)
            if kind == "recall-clicked-away" { clickLowerPage() }
            sleep(8)
            say("browser \(round + 1) \(kind) opened \(status) \(safariFocus())")
            cost(copy, "browser:\(kind)", seconds: 30)
        }
    }
}

func readOutput(_ tool: String, _ arguments: [String]) -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return Data() }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return data
}

struct LogLine {
    let at: Double
    let message: String
}

func recallLog(_ pid: pid_t, from start: Date) -> [LogLine] {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = "yyyy-MM-dd HH:mm:ssZ"
    let data = readOutput(
        "/usr/bin/log",
        [
            "show", "--info", "--style", "ndjson", "--start",
            format.string(from: start.addingTimeInterval(-2)), "--predicate",
            "subsystem == \"io.github.harsha0912.recall\" AND processID == \(pid)",
        ]
    )
    let stamp = DateFormatter()
    stamp.locale = Locale(identifier: "en_US_POSIX")
    stamp.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"
    return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
        guard
            let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
            let time = object["timestamp"] as? String, let date = stamp.date(from: time),
            let message = object["eventMessage"] as? String
        else { return nil }
        return LogLine(at: date.timeIntervalSince(start) * 1000, message: message)
    }
}

final class Typist: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var changed = 0
    private let file: URL
    private var pid: pid_t = 0

    init(_ folder: URL) throws {
        file = folder.appendingPathComponent("screen-\(UUID().uuidString.prefix(6)).txt")
        try "A page of made-up words".write(to: file, atomically: true, encoding: .utf8)
    }

    func start() -> Bool {
        _ = run("/usr/bin/open", ["-a", "TextEdit", file.path])
        var area: AXUIElement?
        _ = wait(20, every: 100_000) {
            guard
                let app = NSRunningApplication.runningApplications(
                    withBundleIdentifier: "com.apple.TextEdit"
                ).first
            else { return false }
            self.pid = app.processIdentifier
            area = search(AXUIElementCreateApplication(app.processIdentifier)) {
                attribute($0, kAXRoleAttribute) as? String == "AXTextArea"
            }
            return area != nil
        }
        guard let area else { return false }
        let box = UncheckedArea(area: area)
        Thread.detachNewThread { [self] in
            var lines: [String] = []
            var step = 0
            while !lock.withLock({ stopped }) {
                step += 1
                lines.append(
                    (0..<9).map { _ in "word\(Int.random(in: 0..<40_000))" }.joined(separator: " ")
                )
                if lines.count > 8 { lines.removeAll() }
                let page = lines.joined(separator: "\n")
                let result = AXUIElementSetAttributeValue(
                    box.area,
                    kAXValueAttribute as CFString,
                    page as CFString
                )
                let shown = attribute(box.area, kAXValueAttribute) as? String
                if result == .success, shown == page {
                    lock.withLock { changed += 1 }
                } else {
                    type(" word\(Int.random(in: 0..<40_000)) word\(step)")
                }
                nudge(step)
                usleep(1_000_000)
            }
        }
        return true
    }

    private func type(_ text: String) {
        for character in text {
            let units = Array(String(character).utf16)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                event?.postToPid(pid)
            }
        }
    }

    private func nudge(_ step: Int) {
        guard let place = CGEvent(source: nil)?.location else { return }
        let point = CGPoint(x: place.x + (step % 2 == 0 ? 1 : -1), y: place.y)
        CGEvent(
            mouseEventSource: nil,
            mouseType: .mouseMoved,
            mouseCursorPosition: point,
            mouseButton: .left
        )?.post(tap: .cghidEventTap)
    }

    var report: String {
        let shown = search(AXUIElementCreateApplication(pid)) {
            attribute($0, kAXRoleAttribute) as? String == "AXTextArea"
        }
        return
            "changed \(lock.withLock { changed }) characters \((shown.flatMap { attribute($0, kAXValueAttribute) as? String } ?? "").count)"
    }

    func front() {
        NSRunningApplication(processIdentifier: pid)?.activate()
    }

    func stop() {
        lock.withLock { stopped = true }
        if pid > 0 { kill(pid, SIGKILL) }
    }
}

struct UncheckedArea: @unchecked Sendable { let area: AXUIElement }

func savedTimes(_ log: [LogLine]) -> [Double] {
    log.filter {
        $0.message.hasPrefix("capture: saved") || $0.message.hasPrefix("capture: updated")
    }.map(\.at)
}

func gaps(_ label: String, _ log: [LogLine], _ from: Double, _ to: Double) {
    let checks = log.filter { $0.message.hasPrefix("capture:") && $0.at >= from && $0.at <= to }
    let saves = savedTimes(log).filter { $0 >= from && $0 <= to }
    func text(_ times: [Double]) -> String {
        let sizes = zip(times, times.dropFirst()).map { $1 - $0 }.sorted()
        guard !sizes.isEmpty else { return "n \(times.count)" }
        return
            "n \(times.count) gap_ms median \(f(sizes[sizes.count / 2], 0)) worst \(f(sizes.last!, 0))"
    }
    say(
        "saving \(label) seconds \(f((to - from) / 1000, 0)) checks \(text(checks.map(\.at))) saves \(text(saves))"
    )
}

func recordRun(_ arguments: [String]) throws {
    let label = arguments[6]
    let ending = arguments[7]
    let folder = URL(fileURLWithPath: arguments[3], isDirectory: true)
    let typist = try Typist(folder.deletingLastPathComponent())
    guard typist.start() else { return say("typing did not start") }
    defer { typist.stop() }
    sleep(3)
    try? FileManager.default.removeItem(at: folder.appendingPathComponent("app-status.json"))
    let begun = Date()
    let copy = try Copy(
        app: arguments[2],
        folder: folder,
        service: arguments[4],
        models: arguments[5]
    )
    let zero = copy.started
    let trace = Process()
    let traceFile = folder.deletingLastPathComponent().appendingPathComponent("trace-\(label).txt")
    if label.contains("trace") {
        trace.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        trace.arguments = ["\(copy.pid)", "7", "1", "-mayDie", "-file", traceFile.path]
        trace.standardOutput = FileHandle.nullDevice
        trace.standardError = FileHandle.nullDevice
        try trace.run()
    }
    let icon = wait(60) { copy.item != nil }.map { _ in now() - zero }
    let menu = wait(60) { copy.menuItem("Settings") != nil }.map { _ in now() - zero }
    let recording = wait(90, every: 10_000) { copy.status()["state"] as? String == "recording" }
        .map { _ in now() - zero }
    let frame =
        !label.contains("first")
        ? nil
        : wait(60, every: 20_000) {
            (copy.status()["sources"] as? [String] ?? []).contains {
                $0.hasPrefix("Visual record") && !$0.contains(" 0 frames")
                    && $0.contains("frames kept")
            }
        }.map { _ in now() - zero }
    if !label.contains("first") { sleep(3) }
    let early = usage(copy.pid)
    sleep(5)
    let later = usage(copy.pid)
    var log = recallLog(copy.pid, from: begun)
    func text(_ value: Double?) -> String { value.map { f($0, 0) } ?? "never" }
    say(
        "record \(label) icon_ms \(text(icon)) menu_ms \(text(menu)) "
            + "sources_ms \(text(log.first { $0.message.hasPrefix("started ") }?.at)) "
            + "recording_ms \(text(recording)) first_save_ms \(text(savedTimes(log).first)) "
            + "first_frame_status_ms \(text(frame)) cpu_ms \(f(early.cpu, 0)) "
            + "next5s_cpu_ms \(f(later.cpu - early.cpu, 0)) app_MB \(f(later.footprint, 1)) "
            + "log_lines \(log.count) screen \(typist.report)"
    )
    if label.contains("first") {
        for line in log.prefix(8) { say("line \(f(line.at, 0)) \(line.message.prefix(130))") }
        for line in copy.status()["sources"] as? [String] ?? [] {
            say("source \(line.prefix(160))")
        }
    }
    if trace.isRunning { trace.waitUntilExit() }
    if ending == "watch" {
        var last = later.footprint
        for step in 1...26 {
            sleep(5)
            let use = usage(copy.pid)
            let jump = abs(use.footprint - last) > 15
            say(
                "watch s \(f(Date().timeIntervalSince(begun), 0)) app_MB \(f(use.footprint, 1)) "
                    + "cpu_ms \(f(use.cpu, 0)) step \(step)"
            )
            if jump || step == 26 {
                for line in copy.status()["sources"] as? [String] ?? [] {
                    say("source \(line.prefix(160))")
                }
                let recent = recallLog(copy.pid, from: begun).suffix(6)
                for line in recent { say("line \(f(line.at, 0)) \(line.message.prefix(130))") }
            }
            last = use.footprint
        }
    }
    if ending == "windows" {
        func mark() -> Double { Date().timeIntervalSince(begun) * 1000 }
        var phases: [(String, Double, Double)] = []
        func phase(_ name: String, _ body: () -> Void) {
            typist.front()
            sleep(2)
            let from = mark()
            body()
            phases.append((name, from, mark()))
        }
        phase("nothing-open") { sleep(30) }
        phase("menu") {
            for _ in 0..<12 {
                openMenu(copy)
                usleep(1_200_000)
            }
        }
        phase("storage") {
            guard openSettings(copy, "settings-while-recording"), let window = copy.window else {
                return
            }
            for _ in 0..<8 {
                for name in ["Storage", "General"] { choose(copy, window, name) }
                usleep(500_000)
            }
        }
        closeWindow(copy)
        phase("closed-again") { sleep(20) }
        log = recallLog(copy.pid, from: begun)
        for (name, from, to) in phases { gaps(name, log, from, to) }
    }
    if ending == "crash" {
        kill(copy.pid, SIGKILL)
        copy.process.waitUntilExit()
    } else {
        let start = now()
        copy.quit()
        say("quit ms \(f(now() - start, 0))")
    }
}

func choose(_ copy: Copy, _ window: AXUIElement, _ name: String) {
    guard
        let outline = search(window, { attribute($0, kAXRoleAttribute) as? String == "AXOutline" }),
        let heading = search(window, { attribute($0, kAXRoleAttribute) as? String == "AXHeading" }),
        let row = elements(outline, kAXRowsAttribute).first(where: { row in
            search(row, { text($0).contains(name) }) != nil
        })
    else { return say("act page missing \(name)") }
    work(copy, "recording-page:\(name)") {
        AXUIElementSetAttributeValue(
            outline,
            kAXSelectedRowsAttribute as CFString,
            [row] as CFArray
        )
        return wait(20, every: 1_000) {
            text(heading).contains(name)
                && (name != "Storage"
                    || search(window) {
                        text($0).contains { $0.hasPrefix("Available on this disk") }
                    } != nil)
        }
    }
}

let arguments = CommandLine.arguments
guard arguments.count >= 6 else { exit(64) }
let mode = arguments[1]
if mode == "record" {
    try recordRun(arguments)
    exit(0)
}
let folder = URL(fileURLWithPath: arguments[3], isDirectory: true)
say(
    "allowed accessibility \(AXIsProcessTrusted()) post \(CGPreflightPostEventAccess()) "
        + "screen \(CGPreflightScreenCaptureAccess()) screens "
        + "\(NSScreen.screens.map { "\(Int($0.frame.width))x\(Int($0.frame.height))@\($0.backingScaleFactor)" })"
)
let copy = try Copy(
    app: arguments[2],
    folder: folder,
    service: arguments[4],
    models: arguments[5]
)
defer { copy.quit() }
AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 10)
let icon = wait(40) { copy.item != nil }
say("launch icon_ms \(icon.map { f($0, 0) } ?? "never") app_MB \(f(usage(copy.pid).footprint, 1))")
let ready = wait(40, every: 20_000) { (copy.status()["state"] as? String) == "paused" }
say(
    "launch ready_ms \(ready.map { f($0 + (icon ?? 0), 0) } ?? "never") cpu_ms \(f(usage(copy.pid).cpu, 0)) "
        + "state \(copy.status()["state"] ?? "none") message \(copy.status()["message"] ?? "none")"
)
let opened = wait(40, every: 5_000) {
    let status = copy.status()
    return status["state"] != nil && (status["message"] as? String) != "Setup pending"
}
say(
    "launch database_ms \(opened.map { f($0, 0) } ?? "never") app_MB \(f(usage(copy.pid).footprint, 1))"
)
if mode == "quick" {
    sleep(3)
    openMenu(copy)
    openMenu(copy)
    if openSettings(copy, "settings-first") {
        pages(copy, idle: 0)
        pages(copy, idle: 0)
        closeWindow(copy)
        sleep(2)
        if openSettings(copy, "settings-again") { closeWindow(copy) }
        sleep(5)
        say("after close app_MB \(f(usage(copy.pid).footprint, 1))")
    }
}
if mode == "idle" {
    sleep(60)
    cost(copy, "closed-before", seconds: 30)
    if openSettings(copy, "settings-first") {
        pages(copy, idle: 20)
        closeWindow(copy)
        sleep(5)
        cost(copy, "closed-after", seconds: 30)
    }
    if let item = copy.menuItem("Search Recall") {
        _ = AXUIElementPerformAction(item, kAXPressAction as CFString)
        sleep(3)
        cost(copy, "search-empty", seconds: 20)
        if openSettings(copy, "settings-over-search") {
            sleep(2)
            cost(copy, "settings-over-search", seconds: 20)
            closeWindow(copy)
        }
    }
    sleep(5)
    cost(copy, "closed-end", seconds: 30)
}
if mode == "welcome" {
    sleep(30)
    say("windows \(shown(copy.pid))")
    cost(copy, "welcome", seconds: 30)
}
if mode == "page" {
    sleep(30)
    cost(copy, "no-browser", seconds: 30)
    let ui = Process()
    ui.executableURL = URL(fileURLWithPath: arguments[2] + "/Contents/MacOS/recall")
    ui.arguments = ["ui"]
    var environment = ProcessInfo.processInfo.environment
    environment["RECALL_DATA_DIR"] = folder.path
    environment["RECALL_KEYCHAIN_SERVICE"] = arguments[4]
    environment["RECALL_MODELS_DIR"] = arguments[5]
    ui.environment = environment
    try ui.run()
    ui.waitUntilExit()
    say("page command exit \(ui.terminationStatus)")
    sleep(45)
    let titles =
        (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        ?? []).filter { ($0["kCGWindowLayer"] as? Int) == 0 }
        .map { "\($0[kCGWindowOwnerName as String] ?? ""):\($0[kCGWindowName as String] ?? "")" }
    say("page windows \(titles)")
    cost(copy, "page-open", seconds: 60)
}
if mode == "browser" {
    sleep(20)
    cost(copy, "no-browser", seconds: 30)
    compareBrowser(copy)
}
if mode == "probe" {
    for second in [1, 5, 15, 40] {
        usleep(useconds_t(second * 1_000_000))
        say(
            "settling +\(second) app_MB \(f(usage(copy.pid).footprint, 1)) family \(copy.family().count)"
        )
    }
    cost(copy, "closed", seconds: 20)
    say("windows \(shown(copy.pid))")
    if let item = copy.item {
        var limit = 60
        dump(item, limit: &limit)
        let start = now()
        DispatchQueue.global().async {
            _ = AXUIElementPerformAction(item, kAXPressAction as CFString)
        }
        let open = wait(8) { shown(copy.pid).contains { $0.layer >= 100 && $0.height > 60 } }
        say(
            "menu opened_ms \(open.map { f($0, 1) } ?? "never") at \(f(now() - start, 1)) \(shown(copy.pid))"
        )
        usleep(500_000)
        if let menu = elements(item).first {
            _ = AXUIElementPerformAction(menu, kAXCancelAction as CFString)
        }
        usleep(500_000)
        say("menu after cancel \(shown(copy.pid))")
    }
    if let settings = copy.menuItem("Settings") {
        let result = AXUIElementPerformAction(settings, kAXPressAction as CFString)
        let open = wait(8) { shown(copy.pid).contains { $0.height > 300 } }
        say(
            "settings press \(result.rawValue) opened_ms \(open.map { f($0, 1) } ?? "never") \(shown(copy.pid))"
        )
        sleep(2)
        if let window = copy.window {
            var limit = 90
            dump(window, limit: &limit)
        }
        cost(copy, "settings", seconds: 20)
    } else {
        say("settings item missing")
    }
}
