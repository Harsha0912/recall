import Foundation

public enum FreePageScrub: Equatable, Sendable {
    case alreadyDone
    case done
    case waitingForReaders
    case notEnoughSpace(needed: Int64, available: Int64)
}

extension RecallDatabase {
    public func scrubFreePagesOnceIfDue(
        rewritten: Bool = false,
        temporaryFolder: URL = FileManager.default.temporaryDirectory,
        availableBytes: (URL) -> Int64? = { DatabaseUpgrade.availableBytes(in: $0) }
    ) throws -> FreePageScrub {
        try database.locked {
            if try Schema.hasScrubbedFreePages(database) { return .alreadyDone }
            if !rewritten {
                let size = try pragma("page_count") * pragma("page_size")
                for folder in [fileURL.deletingLastPathComponent()] {
                    let available = availableBytes(folder) ?? 0
                    guard available >= 2 * size else {
                        return .notEnoughSpace(needed: 2 * size, available: available)
                    }
                }
                do {
                    try rewriteUsingDisk()
                } catch {
                    _ = try? emptyJournal()
                    throw error
                }
            }
            try Schema.markFreePagesScrubbed(database)
            guard try emptyJournal() else { return .waitingForReaders }
            return .done
        }
    }

    private func rewriteUsingDisk() throws {
        defer { try? database.execute("PRAGMA temp_store = DEFAULT") }
        try database.execute("VACUUM")
    }

    private func emptyJournal() throws -> Bool {
        let checkpoint = try database.prepare("PRAGMA wal_checkpoint(TRUNCATE)")
        return try checkpoint.step() && checkpoint.int(at: 0) == 0
    }

    private func pragma(_ name: String) throws -> Int64 {
        let statement = try database.prepare("PRAGMA \(name)")
        guard try statement.step() else { return 0 }
        return Int64(statement.int(at: 0))
    }
}
