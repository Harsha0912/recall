import Foundation
import SQLCipher

final class ReadAhead: @unchecked Sendable {
    static let blockBytes = 1 << 20
    static let pageBytes = 4_096
    static let probes = 32
    static let slowProbes = 8
    static let slowRead = Duration.microseconds(25)
    static let rest = Duration.seconds(60)
    static let memoryShare: UInt64 = 8

    private let lock = NSLock()
    private var busy = false
    private var lastChecked: ContinuousClock.Instant?

    func begin(now: ContinuousClock.Instant = .now) -> Bool {
        lock.withLock {
            if busy { return false }
            if let lastChecked, now - lastChecked < Self.rest { return false }
            busy = true
            return true
        }
    }

    func end(now: ContinuousClock.Instant = .now) {
        lock.withLock {
            busy = false
            lastChecked = now
        }
    }

    static func fits(_ bytes: Int64, memory: UInt64) -> Bool {
        bytes > 0
            && (ProcessInfo.processInfo.environment["PERF_ANY_SIZE"] == "1"
                || UInt64(bytes) <= memory / memoryShare)
    }

    @discardableResult
    static func run(
        _ url: URL,
        memory: UInt64 = ProcessInfo.processInfo.physicalMemory,
        isCold: ([Duration]) -> Bool = looksCold
    ) -> Int64 {
        var connection: OpaquePointer?
        defer { sqlite3_close(connection) }
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(url.path, &connection, flags, nil) == SQLITE_OK else { return 0 }
        var pointer: UnsafeMutablePointer<sqlite3_file>?
        guard
            sqlite3_file_control(connection, "main", SQLITE_FCNTL_FILE_POINTER, &pointer)
                == SQLITE_OK,
            let file = pointer, let methods = file.pointee.pMethods,
            let read = methods.pointee.xRead, let measure = methods.pointee.xFileSize
        else { return 0 }
        var bytes: Int64 = 0
        guard measure(file, &bytes) == SQLITE_OK, fits(bytes, memory: memory) else { return 0 }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: blockBytes, alignment: 16_384)
        defer { buffer.deallocate() }
        let clock = ContinuousClock()
        let times = (0..<Int64(probes)).map { index in
            let page = bytes / Int64(pageBytes) * (2 * index + 1) / Int64(2 * probes)
            return clock.measure {
                _ = read(file, buffer, Int32(pageBytes), page * Int64(pageBytes))
            }
        }
        guard isCold(times) else { return 0 }
        var offset: Int64 = 0
        while offset < bytes {
            let count = min(Int64(blockBytes), bytes - offset)
            guard read(file, buffer, Int32(count), offset) == SQLITE_OK else { break }
            offset += count
        }
        return offset
    }

    static func looksCold(_ times: [Duration]) -> Bool {
        times.filter { $0 > slowRead }.count >= slowProbes
    }
}

extension RecallDatabase {
    public func readAhead() {
        guard ahead.begin() else { return }
        DispatchQueue.global(qos: .userInitiated).async { [ahead, fileURL] in
            ReadAhead.run(fileURL)
            ahead.end()
        }
    }
}
