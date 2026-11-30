import Foundation

extension RecallDatabase {
    /// Makes deleted rows physically unreadable after a delete has committed.
    ///
    /// `PRAGMA secure_delete` (on for every connection) already zeroes the
    /// deleted rows in the database file. Two copies remain:
    /// - The full-text indexes. Deleting from an FTS5 index only adds a
    ///   "this row is gone" marker; the words stay in the old index segment
    ///   until a merge. `optimize` merges every segment into one, which
    ///   drops them, and secure_delete zeroes the old segment pages.
    ///   Skipped with `textDeleted: false`, for deletes that touched no text.
    /// - The WAL, which still holds old copies of the changed pages. A
    ///   TRUNCATE checkpoint copies the pages back and cuts the WAL to zero
    ///   bytes. It cannot finish while another connection is reading; then
    ///   this returns false and the copies go at the next checkpoint.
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
