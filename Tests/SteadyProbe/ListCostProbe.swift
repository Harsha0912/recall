import AppKit
import ScreenCaptureKit

guard ProcessInfo.processInfo.environment["RECALL_CLOUD_JOB"] == "1" else {
    print("REFUSED: cloud Macs only")
    exit(64)
}

let watched = ["replayd", "WindowServer", "launchservicesd", "tccd", "probe"]

func cpu() -> [String: Double] {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/ps")
    task.arguments = ["-axo", "time=,comm="]
    let pipe = Pipe()
    task.standardOutput = pipe
    try? task.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    var found: [String: Double] = [:]
    for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
        let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2 else { continue }
        let name = URL(fileURLWithPath: String(parts[1])).lastPathComponent
        guard watched.contains(name) else { continue }
        found[name, default: 0] += parts[0].split(separator: ":")
            .reduce(0) { $0 * 60 + (Double($1) ?? 0) }
    }
    return found
}

func list() async throws -> (apps: Int, windows: Int) {
    let content = try await SCShareableContent.excludingDesktopWindows(
        false,
        onScreenWindowsOnly: false
    )
    let apps = content.applications.map { ($0.processID, $0.bundleIdentifier) }
    let windows = content.windows.map {
        ($0.windowID, $0.owningApplication?.processID ?? -1, $0.title ?? "", $0.frame, $0.isOnScreen)
    }
    return (apps.count, windows.count)
}

@MainActor
func open(_ count: Int, into windows: inout [NSWindow]) {
    while windows.count < count {
        let index = windows.count
        let window = NSWindow(
            contentRect: NSRect(x: 40 + index % 20 * 30, y: 60 + index / 20 * 25, width: 260, height: 180),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.title = "Window \(index)"
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        windows.append(window)
    }
}

@MainActor
func run() async throws {
    setvbuf(stdout, nil, _IOLBF, 0)
    print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString) cpus \(ProcessInfo.processInfo.activeProcessorCount)")
    let phase = 8.0
    let pace = 0.2
    var windows: [NSWindow] = []
    for count in [10, 300] {
        open(count, into: &windows)
        try await Task.sleep(for: .seconds(3))
        var spent: [Bool: [String: Double]] = [:]
        var perRound: [Double] = []
        var lists = 0
        var waits: [Double] = []
        var size = (apps: 0, windows: 0)
        for round in 0..<3 {
            var totals: [Bool: Double] = [:]
            for listing in round.isMultiple(of: 2) ? [false, true] : [true, false] {
                let before = cpu()
                let began = ContinuousClock.now
                var made = 0
                while ContinuousClock.now - began < .seconds(phase) {
                    let due = began + .seconds(Double(made + 1) * pace)
                    if listing {
                        let asked = ContinuousClock.now
                        size = try await list()
                        let took = ContinuousClock.now - asked
                        waits.append(Double(took.components.attoseconds) / 1e18
                            + Double(took.components.seconds))
                    }
                    made += 1
                    try await Task.sleep(until: due, clock: .continuous)
                }
                let after = cpu()
                if listing { lists += made }
                for (name, time) in after {
                    let used = time - (before[name] ?? 0)
                    spent[listing, default: [:]][name, default: 0] += used
                    totals[listing, default: 0] += used
                }
            }
            let mine = Double(lists) / Double(round + 1)
            perRound.append(((totals[true] ?? 0) - (totals[false] ?? 0)) / mine * 1_000)
        }
        let each = watched.map { name in
            let extra = (spent[true]?[name] ?? 0) - (spent[false]?[name] ?? 0)
            return String(format: "%@ %.2f", name, extra / Double(lists) * 1_000)
        }
        let whole = perRound.reduce(0, +) / Double(perRound.count)
        let sorted = waits.sorted()
        print(
            "RESULT windows \(count) listed_windows \(size.windows) listed_apps \(size.apps) "
                + "lists \(lists) ms_cpu_per_list "
                + String(format: "%.2f ", whole)
                + "rounds \(perRound.map { String(format: "%.2f", $0) }) by \(each) "
                + String(
                    format: "percent_of_core_at_one_every_2s %.2f took_mid_ms %.0f took_max_ms %.0f",
                    whole / 20, sorted[sorted.count / 2] * 1_000, (sorted.last ?? 0) * 1_000
                )
        )
    }
    print("PROBE DONE")
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in
    do {
        try await run()
        exit(0)
    } catch {
        print("PROBE FAILED \(error)")
        exit(1)
    }
}
app.run()
