import Darwin
import Foundation
import SQLCipher

extension RecallDatabase {
    typealias FreeBytes = (URL) -> Int64?
    package static let spaceLeftFree: Int64 = 7_000_000_000

    package static func freeSpace(at folder: URL) -> Int64? {
        let values = try? FileManager.default.attributesOfFileSystem(forPath: folder.path)
        return (values?[.systemFreeSize] as? NSNumber)?.int64Value
    }

    static func clean(
        _ url: URL,
        key: Data,
        leavingOut discarded: Set<String>,
        roomFor copies: Int = 2,
        freeBytes: FreeBytes,
        wanted: @escaping () throws -> Void,
        reached: (HistoryBackup.Step) throws -> Void
    ) throws {
        let clean = URL(fileURLWithPath: url.path + "-clean")
        do {
            let rows: [String: Int]
            do {
                let copy = try Database(url: url, key: key, exclusive: true, creates: false)
                rows = try copy.whileWanted(wanted) {
                    try checkWhole(copy)
                    try requireRoom(for: copies, of: copy, at: url, freeBytes: freeBytes)
                    try copy.execute("PRAGMA journal_mode = OFF")
                    try removeVideo(discarded, from: copy)
                    for index in Schema.searchIndexes where try Schema.hasTable(index, in: copy) {
                        try SearchIndexRewrite(database: copy, index: index).rewriteAtOnce()
                    }
                    if try !Schema.hasScrubbedFreePages(copy) {
                        try Schema.markFreePagesScrubbed(copy)
                    }
                    let counted = try countRows(in: copy)
                    try reached(.indexesRewritten)
                    let rebuild = try copy.prepare("VACUUM INTO ?")
                    try rebuild.bind(clean.path, at: 1)
                    _ = try rebuild.step()
                    return counted
                }
            }
            try reached(.copyRebuilt)
            do {
                let copy = try Database(url: clean, key: key, exclusive: true, creates: false)
                try copy.whileWanted(wanted) { try requireClean(copy, holding: rows) }
            } catch HistoryBackupError.damaged {
                throw HistoryBackupError.copyNotClean
            } catch StorageError.corruptRow(_) {
                throw HistoryBackupError.copyNotClean
            } catch StorageError.sqlite(let code, _) where code & 0xff == SQLITE_CORRUPT {
                throw HistoryBackupError.copyNotClean
            }
        } catch {
            try? FileManager.default.removeItem(at: clean)
            throw error
        }
        guard chmod(clean.path, 0o600) == 0, rename(clean.path, url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func requireClean(_ copy: Database, holding rows: [String: Int]) throws {
        try checkWhole(copy)
        guard try number(copy, "PRAGMA freelist_count") == 0, try countRows(in: copy) == rows
        else { throw HistoryBackupError.copyNotClean }
        for index in Schema.searchIndexes where try Schema.hasTable(index, in: copy) {
            let left = try SearchIndexRewrite(database: copy, index: index).structure()
            guard left.segments.count <= 1, left.merges.isEmpty else {
                throw HistoryBackupError.copyNotClean
            }
        }
    }

    private static func removeVideo(_ files: Set<String>, from copy: Database) throws {
        let remove = try copy.prepare("DELETE FROM video_segments WHERE file = ?")
        for file in files {
            try remove.reset()
            try remove.bind(file, at: 1)
            _ = try remove.step()
        }
    }

    private static func requireRoom(
        for copies: Int,
        of copy: Database,
        at url: URL,
        freeBytes: FreeBytes
    ) throws {
        let needed =
            try spaceLeftFree
            + Int64(copies * number(copy, "PRAGMA page_count") * number(copy, "PRAGMA page_size"))
        let available = freeBytes(url.deletingLastPathComponent()) ?? 0
        guard available >= needed else {
            throw HistoryBackupError.noRoomToClean(needed: needed, available: available)
        }
    }

    private static func countRows(in database: Database) throws -> [String: Int] {
        let tables = try database.prepare(
            "SELECT name FROM pragma_table_list WHERE schema = 'main' AND type = 'table'"
        )
        var rows: [String: Int] = [:]
        while try tables.step() {
            guard let name = tables.string(at: 0) else { continue }
            rows[name] = try number(database, "SELECT count(*) FROM \"\(name)\"")
        }
        return rows
    }

    private static func number(_ database: Database, _ sql: String) throws -> Int {
        let statement = try database.prepare(sql)
        guard try statement.step() else { throw HistoryBackupError.copyNotClean }
        return statement.int(at: 0)
    }
}
