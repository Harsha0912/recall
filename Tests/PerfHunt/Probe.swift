import Darwin
import Foundation

struct Usage {
    var cpu = 0.0
    var footprint = 0.0
    var lifetimePeak = 0.0
    var intervalPeak = 0.0
    var logicalWrites = 0.0
    var diskWrites = 0.0
    var interruptWakes = 0.0
    var idleWakes = 0.0

    static func of(_ pid: Int32 = getpid()) -> Usage {
        var info = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
            }
        }
        guard status == 0 else { return Usage() }
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        let ticks = Double(info.ri_user_time + info.ri_system_time)
        return Usage(
            cpu: ticks * Double(base.numer) / Double(base.denom) / 1e9,
            footprint: Double(info.ri_phys_footprint) / 1_048_576,
            lifetimePeak: Double(info.ri_lifetime_max_phys_footprint) / 1_048_576,
            intervalPeak: Double(info.ri_interval_max_phys_footprint) / 1_048_576,
            logicalWrites: Double(info.ri_logical_writes) / 1e6,
            diskWrites: Double(info.ri_diskio_byteswritten) / 1e6,
            interruptWakes: Double(info.ri_interrupt_wkups),
            idleWakes: Double(info.ri_pkg_idle_wkups)
        )
    }
}

@_silgen_name("proc_reset_footprint_interval")
private func resetFootprintInterval(_ pid: Int32) -> Int32

extension Usage {
    @discardableResult static func resetInterval() -> Bool { resetFootprintInterval(getpid()) == 0 }
}

final class PeakWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var peak = 0.0
    private var running = true

    init() {
        guard ProcessInfo.processInfo.environment["PERF_NOWATCH"] == nil else { return }
        Thread.detachNewThread { [self] in
            while lock.withLock({ running }) {
                let now = Usage.of().footprint
                lock.withLock { peak = max(peak, now) }
                usleep(20_000)
            }
        }
    }

    func take() -> Double {
        lock.withLock {
            defer { peak = 0 }
            return peak
        }
    }

    func stop() { lock.withLock { running = false } }
}

func threadCPU() -> Double {
    Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6
}

func say(_ line: String) {
    print("\nPERF " + line)
    fflush(stdout)
}

func f(_ value: Double, _ places: Int = 1) -> String { String(format: "%.\(places)f", value) }

func spread(_ values: [Double], _ places: Int = 2) -> String {
    let sorted = values.sorted()
    guard !sorted.isEmpty else { return "none" }
    let middle = sorted[sorted.count / 2]
    let high = sorted[min(sorted.count - 1, sorted.count * 95 / 100)]
    let mean = values.reduce(0, +) / Double(values.count)
    return "mean \(f(mean, places)) median \(f(middle, places)) p95 \(f(high, places)) "
        + "max \(f(sorted.last ?? 0, places))"
}

func scratch(_ name: String) throws -> URL {
    let root = ProcessInfo.processInfo.environment["PERF_DIR"] ?? NSTemporaryDirectory()
    let folder = URL(fileURLWithPath: root)
        .appendingPathComponent("perf-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}
