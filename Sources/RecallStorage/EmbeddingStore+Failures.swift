import Foundation

extension EmbeddingStore {
    public static func failureModel(for model: String) -> String {
        "failed:" + model
    }

    @discardableResult
    public func markFailed(_ pending: PendingMoment, model: String) throws -> Bool {
        try database.inTransaction {
            let current = try database.prepare(
                "SELECT \(MomentStore.text), m.window_title FROM moments AS m WHERE m.rowid = ?"
            )
            try current.bind(pending.rowID, at: 1)
            guard try current.step(),
                current.string(at: 0) == pending.moment.text,
                current.string(at: 1) == pending.moment.windowTitle
            else {
                return false
            }
            try insertFailure(kind: .moment, ownerID: pending.rowID, model: model)
            return true
        }
    }

    @discardableResult
    public func markFailed(_ pending: PendingTranscript, model: String) throws -> Bool {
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
            try insertFailure(kind: .transcript, ownerID: id, model: model)
            return true
        }
    }

    @discardableResult
    public func clearFailures(model: String) throws -> Int {
        try database.locked {
            var cleared = 0
            for kind in EmbeddedKind.allCases {
                let statement = try database.prepare("DELETE FROM \(kind.table) WHERE model = ?")
                try statement.bind(Self.failureModel(for: model), at: 1)
                _ = try statement.step()
                cleared += database.changes
            }
            return cleared
        }
    }

    private func insertFailure(kind: EmbeddedKind, ownerID: Int64, model: String) throws {
        let insert = try database.prepare(
            "INSERT OR REPLACE INTO \(kind.table) (\(kind.ownerColumn), model, chunk, vector) "
                + "VALUES (?, ?, 0, zeroblob(0))"
        )
        try insert.bind(ownerID, at: 1)
        try insert.bind(Self.failureModel(for: model), at: 2)
        _ = try insert.step()
    }
}
