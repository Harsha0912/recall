extension EmbeddingStore {
    package func deletions() throws -> Int64 {
        try database.locked {
            let statement = try database.prepare("SELECT generation FROM embedding_queue")
            return try statement.step() ? statement.int64(at: 0) : 0
        }
    }
}
