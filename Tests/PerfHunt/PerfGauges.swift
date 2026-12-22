import Darwin
import Foundation

@testable import RecallStorage

final class PerfGauges: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var worst: [String: Double] = [:]
    private let path: String

    init(folder: URL, database: RecallDatabase) {
        path = folder.appendingPathComponent("gauge").path
        watch("read") { [path] in
            let file = open(path, O_RDONLY)
            guard file >= 0 else { return }
            defer { close(file) }
            _ = fcntl(file, F_NOCACHE, 1)
            var bytes = [UInt8](repeating: 0, count: 262_144)
            pread(file, &bytes, bytes.count, off_t(Int.random(in: 0..<60) * 262_144))
        }
        watch("flush") { [path] in
            let file = open(path + "-write", O_CREAT | O_WRONLY, 0o600)
            guard file >= 0 else { return }
            defer { close(file) }
            let bytes = [UInt8](repeating: 7, count: 16_384)
            pwrite(file, bytes, bytes.count, 0)
            fsync(file)
        }
        watch("lock") { database.database.locked {} }
    }

    static func prepare(_ folder: URL) throws {
        try Data((0..<(16 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
            .write(to: folder.appendingPathComponent("gauge"))
    }

    private func watch(_ name: String, _ body: @escaping () -> Void) {
        let thread = Thread { [self] in
            while !lock.withLock({ stopped }) {
                let start = ContinuousClock.now
                body()
                let took = (ContinuousClock.now - start) / .seconds(1)
                lock.withLock { worst[name] = max(worst[name] ?? 0, took) }
                usleep(250_000)
            }
        }
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    func finish() -> String {
        lock.withLock {
            stopped = true
            return ["read", "flush", "lock"].map {
                String(format: "%@ %.2f", $0 as NSString, worst[$0] ?? 0)
            }.joined(separator: " ")
        }
    }
}
