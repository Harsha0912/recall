import Foundation
import RecallCore

extension MomentStore {
    struct StoredRow {
        var rowID: Int64
        var moment: Moment
    }

    func storedRow(id: UUID) throws -> StoredRow? {
        let statement = try database.prepare(
            "SELECT \(Self.columns), m.rowid FROM moments AS m WHERE m.id = ?"
        )
        try statement.bind(id.uuidString, at: 1)
        guard try statement.step() else { return nil }
        return StoredRow(rowID: statement.int64(at: 9), moment: try Self.moment(from: statement))
    }

    func writeBlocks(of text: String, rowID: Int64, staged: Bool) throws {
        let find = try database.prepare(
            "SELECT id FROM text_blocks WHERE hash = ? AND text = ? LIMIT 1"
        )
        let add = try database.prepare("INSERT INTO text_blocks (hash, text) VALUES (?, ?)")
        let link = try database.prepare(
            "INSERT INTO moment_blocks (moment_rowid, position, block_id) VALUES (?, ?, ?)"
        )
        for (index, block) in TextBlocks.storage.split(text).enumerated() {
            let hash = Int64(bitPattern: TextBlocks.hash(block))
            try find.reset()
            try find.bind(hash, at: 1)
            try find.bind(block, at: 2)
            let blockID: Int64
            if try find.step() {
                blockID = find.int64(at: 0)
            } else {
                try add.reset()
                try add.bind(hash, at: 1)
                try add.bind(block, at: 2)
                _ = try add.step()
                blockID = database.lastInsertRowID
            }
            try link.reset()
            try link.bind(rowID, at: 1)
            try link.bind(staged ? -index - 1 : index, at: 2)
            try link.bind(blockID, at: 3)
            _ = try link.step()
        }
    }

    func replaceBlocksWithStaged(rowID: Int64) throws {
        let release = try database.prepare(
            "DELETE FROM moment_blocks WHERE moment_rowid = ? AND position >= 0"
        )
        try release.bind(rowID, at: 1)
        _ = try release.step()
        let renumber = try database.prepare(
            "UPDATE moment_blocks SET position = -position - 1 WHERE moment_rowid = ?"
        )
        try renumber.bind(rowID, at: 1)
        _ = try renumber.step()
    }

    func index(rowID: Int64, moment: Moment, command: String?) throws {
        let statement = try database.prepare(
            command == nil
                ? """
                INSERT INTO moments_fts(rowid, text, window_title, app_name, url)
                VALUES (?1, ?2, ?3, ?4, ?5)
                """
                : """
                INSERT INTO moments_fts(moments_fts, rowid, text, window_title, app_name, url)
                VALUES (?6, ?1, ?2, ?3, ?4, ?5)
                """
        )
        try statement.bind(rowID, at: 1)
        try statement.bind(moment.text, at: 2)
        try statement.bind(moment.windowTitle, at: 3)
        try statement.bind(moment.appName, at: 4)
        try statement.bind(moment.url, at: 5)
        if let command {
            try statement.bind(command, at: 6)
        }
        _ = try statement.step()
    }

    func forgetVectors(rowID: Int64) throws {
        let statement = try database.prepare(
            "DELETE FROM moment_embeddings WHERE moment_rowid = ?"
        )
        try statement.bind(rowID, at: 1)
        _ = try statement.step()
    }
}
