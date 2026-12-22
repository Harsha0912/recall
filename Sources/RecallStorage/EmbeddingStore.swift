import Foundation
import RecallCore

public final class EmbeddingStore: @unchecked Sendable {
    let database: Database
    let hidden: ShareFilter

    init(database: Database, hidden: ShareFilter = ShareFilter()) {
        self.database = database
        self.hidden = hidden
    }

    func matchesCurrentMoment(_ pending: PendingMoment) throws -> Bool {
        if let generation = pending.chromeGeneration, try deletions() != generation {
            return false
        }
        let current = try database.prepare(
            """
            SELECT \(MomentStore.text), m.window_title FROM moments AS m
            WHERE m.rowid = ? AND m.id = ?
            """
        )
        try current.bind(pending.rowID, at: 1)
        try current.bind(pending.moment.id.uuidString, at: 2)
        return try current.step()
            && current.string(at: 0) == pending.moment.text
            && current.string(at: 1) == pending.moment.windowTitle
    }

    @discardableResult
    public func save(_ vectors: [[Float]], for pending: PendingMoment, model: String) throws -> Bool
    {
        try database.inTransaction {
            guard try matchesCurrentMoment(pending) else { return false }
            try replace(vectors, kind: .moment, ownerID: pending.rowID, model: model)
            return true
        }
    }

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

    private func storedBlobs(kind: EmbeddedKind, ownerID: Int64, model: String) throws -> [Data] {
        let stored = try database.prepare(
            "SELECT vector FROM \(kind.table) WHERE \(kind.ownerColumn) = ? AND model = ? "
                + "ORDER BY chunk"
        )
        try stored.bind(ownerID, at: 1)
        try stored.bind(model, at: 2)
        var blobs: [Data] = []
        while try stored.step() { blobs.append(stored.data(at: 0)) }
        return blobs
    }

    private func replace(_ vectors: [[Float]], kind: EmbeddedKind, ownerID: Int64, model: String)
        throws
    {
        let blobs = vectors.map(VectorBlob.encode)
        guard try blobs.isEmpty || storedBlobs(kind: kind, ownerID: ownerID, model: model) != blobs
        else { return }
        let delete = try database.prepare(
            "DELETE FROM \(kind.table) WHERE \(kind.ownerColumn) = ? AND model = ?"
        )
        try delete.bind(ownerID, at: 1)
        try delete.bind(model, at: 2)
        _ = try delete.step()
        for (chunk, blob) in blobs.enumerated() {
            let insert = try database.prepare(
                "INSERT INTO \(kind.table) (\(kind.ownerColumn), model, chunk, vector) "
                    + "VALUES (?, ?, ?, ?)"
            )
            try insert.bind(ownerID, at: 1)
            try insert.bind(model, at: 2)
            try insert.bind(chunk, at: 3)
            try insert.bind(blob, at: 4)
            _ = try insert.step()
        }
    }
}
