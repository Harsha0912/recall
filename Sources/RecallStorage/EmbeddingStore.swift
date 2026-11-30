import Foundation
import RecallCore

/// Saves the vectors meaning search compares, and finds the rows that still
/// need them.
///
/// Get one from `RecallDatabase.embeddings`. It shares that database's
/// connection. Deleting a moment or a transcript segment deletes its vectors
/// in the database itself (see `Schema.embeddingTables`), so no Swift code
/// has to remember to.
public final class EmbeddingStore: @unchecked Sendable {
    let database: Database

    init(database: Database) {
        self.database = database
    }

    /// Saves the vectors of one moment, replacing any it had.
    ///
    /// Embedding takes time, and the moment can grow or be deleted while the
    /// model runs. So this only saves when the moment still has the text and
    /// title that were embedded, and returns false otherwise. The moment then
    /// stays pending and the next round embeds its new text.
    @discardableResult
    public func save(_ vectors: [[Float]], for pending: PendingMoment, model: String) throws -> Bool
    {
        try database.inTransaction {
            let current = try database.prepare(
                "SELECT text, window_title FROM moments WHERE rowid = ?"
            )
            try current.bind(pending.rowID, at: 1)
            guard try current.step(),
                current.string(at: 0) == pending.moment.text,
                current.string(at: 1) == pending.moment.windowTitle
            else {
                return false
            }
            try replace(vectors, kind: .moment, ownerID: pending.rowID, model: model)
            return true
        }
    }

    /// Saves the vectors of one transcript segment, replacing any it had.
    /// Like the moment version, it saves nothing and returns false when the
    /// segment changed or went away while the model ran.
    @discardableResult
    public func save(_ vectors: [[Float]], for pending: PendingTranscript, model: String) throws
        -> Bool
    {
        guard let id = pending.record.id else { return false }
        return try database.inTransaction {
            let current = try database.prepare(
                "SELECT text, speaker FROM transcript_segments WHERE id = ?"
            )
            try current.bind(id, at: 1)
            guard try current.step(),
                current.string(at: 0) == pending.record.text,
                current.optionalString(at: 1) == pending.record.speaker
            else {
                return false
            }
            try replace(vectors, kind: .transcript, ownerID: id, model: model)
            return true
        }
    }

    /// Deletes vectors made by any model other than `model`. Run when the
    /// model changes, because old vectors cannot be compared with new ones.
    /// Returns how many rows went.
    @discardableResult
    public func deleteVectors(notFrom model: String) throws -> Int {
        try database.locked {
            var deleted = 0
            for kind in EmbeddedKind.allCases {
                let statement = try database.prepare(
                    "DELETE FROM \(kind.table) WHERE model NOT IN (?, ?)"
                )
                try statement.bind(model, at: 1)
                try statement.bind(Self.failureModel(for: model), at: 2)
                _ = try statement.step()
                deleted += database.changes
            }
            return deleted
        }
    }

    /// How many vector rows exist, from every model. Tests use it to check
    /// that deleting history leaves no vector behind.
    public func vectorCount() throws -> Int {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT (SELECT count(*) FROM moment_embeddings)
                     + (SELECT count(*) FROM transcript_embeddings)
                """
            )
            return try statement.step() ? statement.int(at: 0) : 0
        }
    }

    private func replace(_ vectors: [[Float]], kind: EmbeddedKind, ownerID: Int64, model: String)
        throws
    {
        let delete = try database.prepare(
            "DELETE FROM \(kind.table) WHERE \(kind.ownerColumn) = ? AND model = ?"
        )
        try delete.bind(ownerID, at: 1)
        try delete.bind(model, at: 2)
        _ = try delete.step()
        for (chunk, vector) in vectors.enumerated() {
            let insert = try database.prepare(
                "INSERT INTO \(kind.table) (\(kind.ownerColumn), model, chunk, vector) "
                    + "VALUES (?, ?, ?, ?)"
            )
            try insert.bind(ownerID, at: 1)
            try insert.bind(model, at: 2)
            try insert.bind(chunk, at: 3)
            try insert.bind(VectorBlob.encode(vector), at: 4)
            _ = try insert.step()
        }
    }
}
