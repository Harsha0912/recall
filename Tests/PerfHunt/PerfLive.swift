import AppKit
import Darwin
import Foundation
import RecallKit
import RecallStorage

enum PerfMemory {
    static func now() -> Double { Double(read()?.phys_footprint ?? 0) / 1_048_576 }

    static func read() -> task_vm_info_data_t? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info : nil
    }

    static func report(_ name: String) {
        guard let info = read() else { return }
        let peak = Double(info.ledger_phys_footprint_peak) / 1_048_576
        print(String(format: "OP\tMB peak memory, %@\t%.1f\t%.1f\t0\t0\t", name as NSString, peak, peak))
    }
}

final class PerfPeak: @unchecked Sendable {
    private let lock = NSLock()
    private var highest = 0.0
    private var running = true

    init() {
        Thread.detachNewThread { [self] in
            while lock.withLock({ running }) {
                let now = PerfMemory.now()
                lock.withLock { highest = max(highest, now) }
                usleep(1_000)
            }
        }
    }

    func stop() -> Double {
        lock.withLock {
            running = false
            return highest
        }
    }
}

@MainActor
final class PerfStalls {
    private var task: Task<Void, Never>?
    private(set) var worst = 0.0
    private(set) var late = 0.0

    func start() {
        worst = 0
        late = 0
        task = Task { @MainActor [weak self] in
            var last = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(2))
                let now = ContinuousClock.now
                let gap = (now - last) / .milliseconds(1)
                last = now
                guard let self else { return }
                self.worst = max(self.worst, gap)
                if gap > 34 { self.late += gap - 17 }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}

@MainActor
struct PerfLive {
    let folder: URL

    init(_ folder: URL) { self.folder = folder }

    func wait(_ limit: Double = 60, until ready: () -> Bool) async -> Double {
        let start = ContinuousClock.now
        while !ready() {
            if (ContinuousClock.now - start) / .seconds(1) > limit { return -1 }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return (ContinuousClock.now - start) / .milliseconds(1)
    }

    func show(_ name: String, _ values: [Double]) {
        guard let first = values.first else { return }
        let sorted = values.sorted()
        print(
            String(
                format: "OP\t%@\t%.1f\t%.1f\t%.1f\t%.1f\t",
                name as NSString,
                first,
                sorted[sorted.count / 2],
                sorted[0],
                sorted[sorted.count - 1]
            )
        )
    }

    func run() async {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let words: [(String, String)] = [
            ("common word", Ops.common),
            ("medium word", Ops.medium),
            ("rare word", Ops.rare),
            ("three words", "\(PerfText.words[5]) \(PerfText.words[80]) \(PerfText.words[300])"),
        ]
        var values: [String: [Double]] = [:]
        var names: [String] = []
        func note(_ name: String, _ value: Double) {
            if values[name] == nil { names.append(name) }
            values[name, default: []].append(value)
        }
        for _ in 1...3 {
            do {
                let start = ContinuousClock.now
                let database = try Perf.open(folder)
                let panel = Perf.panel(database, folder)
                var state = MenuState()
                state.isDatabaseOpen = true
                let controller = SearchPanelController()
                controller.show(search: panel, state: state) { _ in true }
                controller.window?.displayIfNeeded()
                let drawn = (ContinuousClock.now - start) / .milliseconds(1)
                guard let model = controller.model else { return print("LIVE no model") }
                note("app: Search window drawn", drawn)
                note("app: Search shows latest moments", drawn + (await wait { !model.items.isEmpty }))
                try await Task.sleep(for: .milliseconds(600))
                let stalls = PerfStalls()
                for (name, word) in words {
                    model.request.query = ""
                    _ = await wait { model.completed == model.request }
                    stalls.start()
                    let typed = ContinuousClock.now
                    var seen: Double?
                    func look() {
                        if seen == nil, let done = model.completed, !done.query.isEmpty {
                            seen = (ContinuousClock.now - typed) / .milliseconds(1)
                        }
                    }
                    for length in 1...word.count {
                        model.request.query = String(word.prefix(length))
                        guard length < word.count else { break }
                        for _ in 0..<15 {
                            try await Task.sleep(for: .milliseconds(10))
                            look()
                        }
                    }
                    let settled = await wait {
                        look()
                        return model.completed == model.request
                    }
                    stalls.stop()
                    note("app: \(name), last key to results", settled)
                    note("app: \(name), first key to any results", seen ?? -1)
                    note("app: \(name), longest frozen while typing", stalls.worst)
                    note("app: \(name), total frozen while typing", stalls.late)
                }
                stalls.start()
                let asked = ContinuousClock.now
                controller.enterRecent()
                _ = await wait { model.timeline.map { !$0.player.loading } ?? false }
                note("app: Timeline opens", (ContinuousClock.now - asked) / .milliseconds(1))
                stalls.stop()
                note("app: Timeline, longest frozen", stalls.worst)
                controller.window?.close()
                try await Task.sleep(for: .milliseconds(400))
            } catch { print("LIVE failed \(error)") }
        }
        for name in names { show(name, values[name] ?? []) }
    }
}
