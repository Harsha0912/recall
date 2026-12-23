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
        try scrubFreePagesOnceIfDue(
            rewritten: rewritten,
            temporaryFolder: temporaryFolder,
            availableBytes: availableBytes,
            rewrite: { try $0.execute("VACUUM") }
        )
    }

    func scrubFreePagesOnceIfDue(
        rewritten: Bool = false,
        temporaryFolder: URL = FileManager.default.temporaryDirectory,
        availableBytes: (URL) -> Int64? = { DatabaseUpgrade.availableBytes(in: $0) },
        rewrite: (Database) throws -> Void
    ) throws -> FreePageScrub {
        try database.locked {
            if try Schema.hasScrubbedFreePages(database) { return .alreadyDone }
            try BackupLine.requireWhole(in: database)
            if !rewritten {
                _ = try emptyJournal()
                let size = try pragma("page_count") * pragma("page_size")
                for folder in [fileURL.deletingLastPathComponent(), temporaryFolder] {
                    let available = availableBytes(folder) ?? 0
                    guard available >= 2 * size else {
                        return .notEnoughSpace(needed: 2 * size, available: available)
                    }
                }
                do {
                    try usingDiskForTemporaryFiles { try rewrite(database) }
                } catch {
                    _ = try? emptyJournal()
                    throw error
                }
            }
            if rewritten { database.setBusyTimeout(milliseconds: 250) }
            let emptied = Result { try emptyJournal() }
            if rewritten {
                database.setBusyTimeout(milliseconds: Database.busyTimeoutMilliseconds)
            }
            guard try emptied.get() else { return .waitingForReaders }
            try Schema.markFreePagesScrubbed(database)
            return .done
        }
    }

    private func usingDiskForTemporaryFiles(_ body: () throws -> Void) throws {
        try database.execute("PRAGMA temp_store = FILE")
        defer { try? database.execute("PRAGMA temp_store = DEFAULT") }
        try body()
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
