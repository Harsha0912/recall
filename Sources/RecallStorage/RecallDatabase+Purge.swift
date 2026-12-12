import Foundation

extension RecallDatabase {
    @discardableResult
    public func purgeDeletedContent(textDeleted: Bool = true) throws -> Bool {
        let wantsText = textDeleted || hasPendingPurge
        let finished = try database.locked {
            if wantsText {
                try database.execute(
                    """
                    INSERT INTO moments_fts(moments_fts) VALUES ('optimize');
                    INSERT INTO transcripts_fts(transcripts_fts) VALUES ('optimize');
                    """
                )
            }
            let statement = try database.prepare("PRAGMA wal_checkpoint(TRUNCATE)")
            guard try statement.step() else { return false }
            return statement.int(at: 0) == 0
        }
        if finished && wantsText {
            try? FileManager.default.removeItem(at: purgeMarker)
        }
        return finished
    }

    public var hasPendingPurge: Bool {
        FileManager.default.fileExists(atPath: purgeMarker.path)
    }

    public func markPurgePending() {
        FileManager.default.createFile(
            atPath: purgeMarker.path,
            contents: Data(),
            attributes: [.posixPermissions: 0o600]
        )
    }

    @discardableResult
    public func finishPendingPurge() throws -> Bool {
        guard hasPendingPurge, purgeRunning.try() else { return false }
        defer { purgeRunning.unlock() }
        return try purgeDeletedContent()
    }
}
