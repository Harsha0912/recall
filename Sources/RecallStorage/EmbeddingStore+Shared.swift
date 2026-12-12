import CryptoKit
import Foundation

public struct ChunkVector: Equatable, Sendable {
    public var key: Data
    public var vector: [Float]?

    public init(key: Data, vector: [Float]?) {
        self.key = key
        self.vector = vector
    }
}

extension EmbeddingStore {
    public static func chunkKey(model: String, text: String) -> Data {
        Data(SHA256.hash(data: Data((model + "\u{0}" + text).utf8)).prefix(16))
    }

    public func storedChunkKeys(_ keys: [Data]) throws -> Set<Data> {
        try database.locked {
            let statement = try database.prepare(
                "SELECT 1 FROM embedding_vectors WHERE chunk_key = ?"
            )
            var found: Set<Data> = []
            for key in Set(keys) {
                try statement.reset()
                try statement.bind(key, at: 1)
                if try statement.step() {
                    found.insert(key)
                }
            }
            return found
        }
    }

    @discardableResult
    public func save(_ chunks: [ChunkVector], for pending: PendingMoment, model: String) throws
        -> Bool
    {
        do {
            return try database.inTransaction {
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
                try link(chunks, to: pending.rowID, model: model)
                return true
            }
        } catch SharedVectorMissing.vanished {
            return false
        }
    }

    private func link(_ chunks: [ChunkVector], to rowID: Int64, model: String) throws {
        let clear = try database.prepare(
            "DELETE FROM moment_embeddings WHERE moment_rowid = ? AND model = ?"
        )
        try clear.bind(rowID, at: 1)
        try clear.bind(model, at: 2)
        _ = try clear.step()
        let add = try database.prepare(
            "INSERT OR IGNORE INTO embedding_vectors (chunk_key, vector) VALUES (?, ?)"
        )
        let find = try database.prepare("SELECT id FROM embedding_vectors WHERE chunk_key = ?")
        let insert = try database.prepare(
            """
            INSERT INTO moment_embeddings (moment_rowid, model, chunk, vector, vector_id)
            VALUES (?, ?, ?, zeroblob(0), ?)
            """
        )
        for (chunk, piece) in chunks.enumerated() {
            if let vector = piece.vector {
                try add.reset()
                try add.bind(piece.key, at: 1)
                try add.bind(VectorBlob.encode(vector), at: 2)
                _ = try add.step()
            }
            try find.reset()
            try find.bind(piece.key, at: 1)
            guard try find.step() else { throw SharedVectorMissing.vanished }
            try insert.reset()
            try insert.bind(rowID, at: 1)
            try insert.bind(model, at: 2)
            try insert.bind(chunk, at: 3)
            try insert.bind(find.int64(at: 0), at: 4)
            _ = try insert.step()
        }
    }
}

private enum SharedVectorMissing: Error {
    case vanished
}
