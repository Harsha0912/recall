import ApplicationServices
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let args = CommandLine.arguments
let name = args[1], program = args[2], out = args[3], seconds = Double(args[4])!

func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
}
func buttons(_ app: AXUIElement) -> Int {
    var queue = attribute(app, "AXWindows") as? [AXUIElement] ?? []
    var index = 0, count = 0
    while index < queue.count, index < 300 {
        if attribute(queue[index], "AXRole") as? String == "AXButton",
            attribute(queue[index], "AXSubrole") == nil { count += 1 }
        queue += attribute(queue[index], "AXChildren") as? [AXUIElement] ?? []
        index += 1
    }
    return count
}
func shows(_ pid: Int32) -> Bool {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.contains {
        ($0["kCGWindowOwnerPID"] as? Int32) == pid && ($0["kCGWindowLayer"] as? Int) == 0
            && ((($0["kCGWindowBounds"] as? [String: Any])?["Height"] as? Double) ?? 0) > 100
    }
}
func load() -> Double { var value = [0.0]; getloadavg(&value, 1); return value[0] }
func text(_ value: Double?) -> String { value.map { String(format: "%.2f", $0) } ?? "never" }

final class Notes: @unchecked Sendable {
    let lock = NSLock()
    var asked: Date?, sampled = false, shown: Double?, answered: Double?, ready: Double?
    var longest = 0.0, longestAt = 0.0, asks = 0, waits: [String] = [], late = 0.0
}
let notes = Notes()
let process = Process()
process.executableURL = URL(fileURLWithPath: program)
process.standardOutput = FileHandle.nullDevice
process.standardError = FileHandle.nullDevice
let before = load()
let began = Date()
try process.run()
let pid = process.processIdentifier
func now() -> Double { Date().timeIntervalSince(began) }

Thread.detachNewThread {
    var last = now()
    while true {
        let seen = shows(pid), time = now()
        notes.lock.withLock {
            if seen, notes.shown == nil { notes.shown = time }
            notes.late = max(notes.late, time - last)
        }
        last = time
        usleep(100_000)
    }
}
Thread.detachNewThread {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 60)
    while true {
        let start = Date(), at = now()
        notes.lock.withLock { notes.asked = start }
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(app, "AXRole" as CFString, &value)
        let took = Date().timeIntervalSince(start)
        notes.lock.withLock {
            notes.asked = nil
            notes.asks += 1
            if result == .success, notes.answered == nil { notes.answered = now() }
            if took > notes.longest { notes.longest = took; notes.longestAt = at }
            if took > 0.5 { notes.waits.append("\(text(took)) s at \(text(at))") }
        }
        if notes.lock.withLock({ notes.shown != nil && notes.ready == nil }), buttons(app) > 0 {
            notes.lock.withLock { notes.ready = now() }
        }
        usleep(100_000)
    }
}
Thread.detachNewThread {
    while true {
        usleep(100_000)
        let slow = notes.lock.withLock { () -> Bool in
            guard let asked = notes.asked, !notes.sampled, Date().timeIntervalSince(asked) > 1.5 else { return false }
            notes.sampled = true
            return true
        }
        guard slow else { continue }
        let sample = Process()
        sample.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        sample.arguments = ["\(pid)", "1", "-file", "\(out)/\(name).txt"]
        sample.standardOutput = FileHandle.nullDevice
        sample.standardError = FileHandle.nullDevice
        try? sample.run()
        sample.waitUntilExit()
    }
}
Thread.sleep(forTimeInterval: seconds)
let alive = process.isRunning
notes.lock.withLock {
    print("RESULT \(name) window \(text(notes.shown)) answers \(text(notes.answered)) buttons \(text(notes.ready)) longest wait \(text(notes.longest)) at \(text(notes.longestAt)) asks \(notes.asks) load \(text(before)) to \(text(load())) watcher late \(text(notes.late)) running \(alive)")
    if !notes.waits.isEmpty { print("  WAITS \(notes.waits.joined(separator: ", "))") }
}
exit(0)
