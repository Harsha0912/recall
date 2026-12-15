import Foundation
import RecallCore

extension MomentStore {
    struct StoredRow {
        var rowID: Int64
        var moment: Moment
    }

    package func rowID(for id: UUID) throws -> Int64? {
        try database.locked {
            let shown = try shownSQL("")
            let statement = try database.prepare(
                "SELECT rowid FROM moments WHERE id = ? AND \(shown)"
            )
            try statement.bind(id.uuidString, at: 1)
            return try statement.step() ? statement.int64(at: 0) : nil
        }
    }

    func storedRow(id: UUID) throws -> StoredRow? {
        let statement = try database.prepare(
            "SELECT \(Self.columns), m.rowid FROM moments AS m WHERE m.id = ?"
        )
        try statement.bind(id.uuidString, at: 1)
        guard try statement.step() else { return nil }
        return StoredRow(rowID: statement.int64(at: 9), moment: try Self.moment(from: statement))
    }

    func writeBlocks(of text: String, rowID: Int64) throws {
        try relinkBlocks(rowID: rowID, to: blockIDs(of: text), from: [])
    }

    func rewriteBlocks(of text: String, rowID: Int64) throws {
        let read = try database.prepare(
            "SELECT block_id FROM moment_blocks WHERE moment_rowid = ? ORDER BY position"
        )
        try read.bind(rowID, at: 1)
        var old: [Int64] = []
        while try read.step() {
            old.append(read.int64(at: 0))
        }
        try relinkBlocks(rowID: rowID, to: blockIDs(of: text), from: old)
    }

    private func blockIDs(of text: String) throws -> [Int64] {
        let find = try database.prepare(
            "SELECT id FROM text_blocks WHERE hash = ? AND text = ? LIMIT 1"
        )
        let add = try database.prepare("INSERT INTO text_blocks (hash, text) VALUES (?, ?)")
        return try TextBlocks.storage.split(text).map { block -> Int64 in
            let hash = Int64(bitPattern: TextBlocks.hash(block))
            try find.reset()
            try find.bind(hash, at: 1)
            try find.bind(block, at: 2)
            if try find.step() {
                return find.int64(at: 0)
            }
            try add.reset()
            try add.bind(hash, at: 1)
            try add.bind(block, at: 2)
            _ = try add.step()
            return database.lastInsertRowID
        }
    }

    private func relinkBlocks(rowID: Int64, to new: [Int64], from old: [Int64]) throws {
        let add = try database.prepare(
            "INSERT INTO moment_blocks (moment_rowid, position, block_id) VALUES (?, ?, ?)"
        )
        let change = try database.prepare(
            "UPDATE moment_blocks SET block_id = ? WHERE moment_rowid = ? AND position = ?"
        )
        var replaced: Set<Int64> = []
        for (position, blockID) in new.enumerated() {
            if position >= old.count {
                try add.reset()
                try add.bind(rowID, at: 1)
                try add.bind(position, at: 2)
                try add.bind(blockID, at: 3)
                _ = try add.step()
            } else if old[position] != blockID {
                replaced.insert(old[position])
                try change.reset()
                try change.bind(blockID, at: 1)
                try change.bind(rowID, at: 2)
                try change.bind(position, at: 3)
                _ = try change.step()
            }
        }
        let trim = try database.prepare(
            "DELETE FROM moment_blocks WHERE moment_rowid = ? AND position >= ?"
        )
        try trim.bind(rowID, at: 1)
        try trim.bind(new.count, at: 2)
        _ = try trim.step()
        let release = try database.prepare(
            """
            DELETE FROM text_blocks WHERE id = ?1
            AND NOT EXISTS (SELECT 1 FROM moment_blocks WHERE block_id = ?1)
            """
        )
        for blockID in replaced {
            try release.reset()
            try release.bind(blockID, at: 1)
            _ = try release.step()
        }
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
