import AppKit
import CoreGraphics
import Darwin
import Foundation

@testable import RecallScreen

setvbuf(stdout, nil, _IOLBF, 0)
guard ProcessInfo.processInfo.environment["PERF_CLOUD_MAC"] == "1" else {
    print("Run it only on a cloud Mac.")
    exit(3)
}
let words = Array(CommandLine.arguments.dropFirst())
guard words.count == 2, let wanted = Int(words[1]) else {
    print("Usage: WindowReads BUNDLE_ID WINDOWS")
    exit(2)
}

func processes() -> [(pid: Int32, path: String)] {
    var pids = [Int32](repeating: 0, count: 8_192)
    let bytes = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
    return pids.prefix(max(0, Int(bytes))).compactMap { pid in
        var path = [CChar](repeating: 0, count: 4_096)
        guard pid > 0, proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
        return (pid, String(cString: path))
    }
}

func cpu(_ pid: Int32) -> Double {
    var info = rusage_info_v4()
    let status = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
        }
    }
    guard status == 0 else { return 0 }
    var base = mach_timebase_info_data_t()
    mach_timebase_info(&base)
    let ticks = Double(info.ri_user_time + info.ri_system_time)
    return ticks * Double(base.numer) / Double(base.denom) / 1e6
}

func windows(of pid: Int32) -> [ScreenWindow] {
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
    return list.compactMap { info in
        guard info[kCGWindowOwnerPID as String] as? Int32 == pid,
            let number = info[kCGWindowNumber as String] as? UInt32,
            info[kCGWindowLayer as String] as? Int == 0,
            let bounds = info[kCGWindowBounds as String] as? NSDictionary,
            let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
        else { return nil }
        let title = info[kCGWindowName as String] as? String ?? ""
        return ScreenWindow(windowID: number, processID: pid, title: title, frame: frame)
    }.filter(\.mayShowAPage)
}

func middle(_ values: [Double]) -> Double {
    values.isEmpty ? 0 : values.sorted()[values.count / 2]
}

func text(_ value: Double) -> String { String(format: "%.2f", value) }

guard AccessibilityReader.isTrusted,
    let app = NSRunningApplication.runningApplications(withBundleIdentifier: words[0]).first
else {
    print("READS cannot run: trusted \(AccessibilityReader.isTrusted), browser not found")
    exit(4)
}
let pid = app.processIdentifier
let folder = app.bundleURL?.path ?? "/none"
let addresses = BrowserWindowAddresses()

func read(_ list: [ScreenWindow], with records: WindowRecords) -> Int {
    addresses.recordedReads(
        windows: list,
        browserPIDs: [pid],
        records: records,
        deadline: ContinuousClock.now + addresses.budget
    ).addresses.count
}

var list = windows(of: pid)
for _ in 0..<40 where list.count != wanted || read(list, with: WindowRecords()) != wanted {
    usleep(500_000)
    list = windows(of: pid)
}
print("READS \(wanted) wanted, \(list.count) listed, \(read(list, with: WindowRecords())) read")
guard list.count == wanted else { exit(5) }

enum Mode: String, CaseIterable { case none, two, all }
var took: [Mode: [Double]] = [:]
var own: [Mode: [Double]] = [:]
var browser: [Mode: [Double]] = [:]
var missed: [Mode: Int] = [:]
let rounds = 20
for block in 0..<6 {
    for mode in block % 2 == 0 ? Mode.allCases : Mode.allCases.reversed() {
        let kept = WindowRecords()
        if mode == .two { _ = read(list, with: kept) }
        usleep(500_000)
        let helpers = processes().filter { $0.path.hasPrefix(folder) }.map(\.pid)
        let before = (cpu(getpid()), helpers.map(cpu).reduce(0, +))
        for _ in 0..<rounds {
            let start = ContinuousClock.now
            if mode != .none {
                let found = read(list, with: mode == .two ? kept : WindowRecords())
                missed[mode, default: 0] += wanted - found
                took[mode, default: []].append((ContinuousClock.now - start) / .milliseconds(1))
            }
            usleep(200_000)
        }
        own[mode, default: []].append((cpu(getpid()) - before.0) / Double(rounds))
        browser[mode, default: []].append(
            (helpers.map(cpu).reduce(0, +) - before.1) / Double(rounds)
        )
    }
}
for mode in Mode.allCases {
    let waits = took[mode] ?? []
    print(
        "READS RESULT windows \(wanted) mode \(mode.rawValue): wait middle \(text(middle(waits)))"
            + " longest \(text(waits.max() ?? 0)) ms, own CPU \(text(middle(own[mode] ?? [])))"
            + " ms, browser CPU \(text(middle(browser[mode] ?? []))) ms a check"
            + " (lowest \(text(browser[mode]?.min() ?? 0)), highest"
            + " \(text(browser[mode]?.max() ?? 0))), pages missed \(missed[mode] ?? 0)"
    )
}
