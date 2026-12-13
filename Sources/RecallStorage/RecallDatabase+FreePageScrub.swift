import Foundation

public enum FreePageScrub: Equatable, Sendable {
    case alreadyDone
    case done(checkpointBusy: Bool)
    case notEnoughSpace(needed: Int64, available: Int64)
}

extension RecallDatabase {
    public func scrubFreePagesOnceIfDue(
        availableBytes: (URL) -> Int64? = { DatabaseUpgrade.availableBytes(in: $0) }
    ) throws -> FreePageScrub {
        try database.locked {
            if try Schema.hasScrubbedFreePages(database) { return .alreadyDone }
            let needed = try 2 * pragma("page_count") * pragma("page_size")
            let available = availableBytes(fileURL.deletingLastPathComponent()) ?? 0
            guard available >= needed else {
                return .notEnoughSpace(needed: needed, available: available)
            }
            try database.execute("VACUUM")
            try Schema.markFreePagesScrubbed(database)
            let checkpoint = try database.prepare("PRAGMA wal_checkpoint(TRUNCATE)")
            let busy = try checkpoint.step() && checkpoint.int(at: 0) != 0
            return .done(checkpointBusy: busy)
        }
    }

    private func pragma(_ name: String) throws -> Int64 {
        let statement = try database.prepare("PRAGMA \(name)")
        guard try statement.step() else { return 0 }
        return Int64(statement.int(at: 0))
    }
}
