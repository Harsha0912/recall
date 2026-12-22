import Foundation

extension RecallDatabase {
    @discardableResult
    public func purgeDeletedContent(textDeleted: Bool = true) throws -> Bool {
        guard textDeleted || hasPendingPurge else { return try emptyJournal() }
        return try purgeRunning.withLock { try purgeText() }
    }

    func purgeText(
        pages: Int = SearchIndexRewrite.pagesPerStep,
        afterStep: (Duration) throws -> Void = SearchIndexRewrite.letOthersIn
    ) throws -> Bool {
        let mark = purgeMark
        if mark?.starts(with: Self.journalOnly) != true {
            for index in Schema.searchIndexes {
                try SearchIndexRewrite(database: database, index: index, pages: pages)
                    .run(afterStep: afterStep)
            }
        }
        let finished = try emptyJournal()
        try? database.inTransaction {
            guard purgeMark == mark else { return }
            if finished {
                try? FileManager.default.removeItem(at: purgeMarker)
            } else {
                writePurgeMark(Self.journalOnly + Data(UUID().uuidString.utf8))
            }
        }
        return finished
    }

    public var hasPendingPurge: Bool {
        FileManager.default.fileExists(atPath: purgeMarker.path)
    }

    public func markPurgePending() {
        writePurgeMark(Data(UUID().uuidString.utf8))
    }

    @discardableResult
    public func finishPendingPurge() throws -> Bool {
        guard hasPendingPurge, purgeRunning.try() else { return false }
        defer { purgeRunning.unlock() }
        return try purgeText()
    }

    private static let journalOnly = Data("journal ".utf8)

    private var purgeMark: Data? { try? Data(contentsOf: purgeMarker) }

    private func writePurgeMark(_ mark: Data) {
        FileManager.default.createFile(
            atPath: purgeMarker.path,
            contents: mark,
            attributes: [.posixPermissions: 0o600]
        )
    }

    private func emptyJournal() throws -> Bool {
        try database.locked {
            let statement = try database.prepare("PRAGMA wal_checkpoint(TRUNCATE)")
            guard try statement.step() else { return false }
            return statement.int(at: 0) == 0
        }
    }
}
