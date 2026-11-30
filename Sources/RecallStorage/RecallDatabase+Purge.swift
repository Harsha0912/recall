import Foundation

extension RecallDatabase {
    @discardableResult
    public func purgeDeletedContent(textDeleted: Bool = true) throws -> Bool {
        try database.locked {
            if textDeleted {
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
    }
}
