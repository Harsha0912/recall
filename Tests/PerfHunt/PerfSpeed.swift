import Darwin
import Foundation

final class PerfSpeed: @unchecked Sendable {
    private let lock = NSLock()
    private var costs: [Double] = []
    private var stopped = false

    init() {
        let thread = Thread { [self] in
            var value = 1.0
            while !lock.withLock({ stopped }) {
                let start = Self.cpu()
                for step in 1...400_000 { value = (value + Double(step)).squareRoot() }
                let cost = Self.cpu() - start
                lock.withLock { costs.append(cost) }
                usleep(200_000)
            }
            if value < 0 { print(value) }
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
            return String(format: "%.1f to %.1f", sorted[sorted.count / 2], last)
        }
    }
}
