import Darwin
import Foundation

final class PerfSpeed: @unchecked Sendable {
    private let lock = NSLock()
    private var costs: [Double] = []
    private var stopped = false
    private var kept: UInt64 = 0

    init() {
        let thread = Thread { [self] in
            var value = UInt64(getpid())
            while !lock.withLock({ stopped }) {
                let start = Self.cpu()
                for _ in 0..<2_000_000 { value = value &* 6_364_136_223_846_793_005 &+ (value >> 7) }
                let cost = Self.cpu() - start
                lock.withLock {
                    costs.append(cost)
                    kept = value
                }
                usleep(200_000)
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    static func cpu() -> Double {
        var time = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
        return Double(time.tv_sec) * 1_000 + Double(time.tv_nsec) / 1_000_000
    }

    func finish() -> String {
        lock.withLock {
            stopped = true
            let sorted = costs.sorted()
            guard let last = sorted.last else { return "none" }
            return String(format: "%.1f to %.1f #%d", sorted[sorted.count / 2], last, Int(kept % 10))
        }
    }
}
