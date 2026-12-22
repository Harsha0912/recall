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
        guard let bar = attribute(app, "AXExtrasMenuBar") else { return nil }
        return elements(bar as! AXUIElement).first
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
    let top = other.filter { $0.key != "WindowServer" }.sorted { $0.value > $1.value }.prefix(4)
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

let arguments = CommandLine.arguments
guard arguments.count >= 6 else { exit(64) }
let mode = arguments[1]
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
