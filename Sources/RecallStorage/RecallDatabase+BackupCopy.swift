import Darwin
import Foundation
import SQLCipher

struct SafetyCopy: Equatable, Sendable {
    let url: URL
    private let inode: UInt64

    init(at url: URL) throws {
        self.url = url
        inode = try Self.inode(of: url)
    }

    var isStillThere: Bool { (try? Self.inode(of: url)) == inode }

    private static func inode(of url: URL) throws -> UInt64 {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return info.st_ino
    }
}

extension RecallDatabase {
    func copyForBackup(to target: URL, key: Data) throws
        -> (schema: Int, line: BackupLine?)
    {
        guard !hasPendingPurge else { throw HistoryBackupError.deletionUnfinished }
        let journal = URL(fileURLWithPath: fileURL.path + "-wal")
        try database.inTransaction {
            guard !hasPendingPurge else { throw HistoryBackupError.deletionUnfinished }
            try Self.clone(fileURL, to: target)
            if FileManager.default.fileExists(atPath: journal.path) {
                try Self.clone(journal, to: URL(fileURLWithPath: target.path + "-wal"))
            }
        }
        return try Self.blamingThisMac {
            try Self.settle(target, key: key)
            let copy = try Database(url: target, key: key, exclusive: true)
            try copy.execute("DROP TABLE IF EXISTS backup_retirement")
            try Self.checkWhole(copy)
            return (try Schema.version(of: copy), try BackupLine.read(from: copy))
        }
    }

    @discardableResult
    func keepSafetyCopy(
        key: Data,
        now: Date,
        through staging: BackupStaging,
        reached: (HistoryBackup.Step) throws -> Void = { _ in }
    ) throws -> SafetyCopy? {
        guard !hasPendingPurge else { throw HistoryBackupError.deletionUnfinished }
        let (line, schema) = try Self.blamingThisMac {
            try database.locked {
                (try BackupLine.read(from: database), try Schema.version(of: database))
            }
        }
        guard line == nil else { return nil }
        let name =
            RecallDatabase.fileName + DatabaseUpgrade.backupInfix + DatabaseUpgrade.stamp(now)
        let target = directory.appendingPathComponent(name)
        let draft = staging.url("safety-copy")
        let journal = URL(fileURLWithPath: fileURL.path + "-wal")
        var placed: SafetyCopy?
        do {
            try Self.blamingThisMac {
                try database.inTransaction {
                    guard !hasPendingPurge, try BackupRetirement.pending(in: database) == nil else {
                        throw HistoryBackupError.deletionUnfinished
                    }
                    try Self.clone(fileURL, to: draft)
                    try reached(.databaseCloned)
                    if FileManager.default.fileExists(atPath: journal.path) {
                        try Self.clone(journal, to: URL(fileURLWithPath: draft.path + "-wal"))
                    }
                    try reached(.journalCloned)
                    try Self.settle(draft, key: key)
                    try DurableFile.sync(draft)
                    try reached(.copySettled)
                    guard renamex_np(draft.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
                        let code = errno
                        guard code != EEXIST else { throw CocoaError(.fileWriteFileExists) }
                        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
                    }
                    placed = try SafetyCopy(at: target)
                    try DurableFile.sync(directory)
                }
                try reached(.copyPlaced)
                let copy = try Database(url: target, key: key)
                guard try Schema.version(of: copy) == schema else {
                    throw HistoryBackupError.incomplete
                }
                try Self.checkWhole(copy)
            }
            try reached(.copyChecked)
            return placed
        } catch {
            if placed != nil { try? DatabaseUpgrade.removeBackup(named: name, in: directory) }
            throw error
        }
    }

    func requireKey(_ key: Data) throws {
        do {
            _ = try Schema.version(of: Database(url: fileURL, key: key))
        } catch StorageError.wrongKey {
            throw HistoryBackupError.keysDoNotMatch
        }
    }

    private static func settle(_ url: URL, key: Data) throws {
        do {
            let copy = try Database(url: url, key: key, exclusive: true)
            try copy.execute("PRAGMA wal_checkpoint(TRUNCATE)")
            try copy.execute("PRAGMA journal_mode = DELETE")
        } catch StorageError.wrongKey {
            throw HistoryBackupError.keysDoNotMatch
        }
    }

    private static func blamingThisMac<Result>(_ body: () throws -> Result) throws -> Result {
        do {
            return try body()
        } catch HistoryBackupError.damaged {
            throw HistoryBackupError.localHistoryDamaged
        } catch StorageError.sqlite(let code, _) where code & 0xff == SQLITE_CORRUPT {
            throw HistoryBackupError.localHistoryDamaged
        }
    }

    private static func clone(_ source: URL, to target: URL) throws {
        guard clonefile(source.path, target.path, UInt32(CLONE_NOFOLLOW)) != 0 else { return }
        let code = errno
        guard code != ENOTSUP else { throw HistoryBackupError.diskCannotClone }
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    static func checkWhole(_ database: Database) throws {
        do {
            let pages = try database.prepare("PRAGMA cipher_integrity_check")
            guard try !pages.step() else { throw HistoryBackupError.damaged }
            let rows = try database.prepare("PRAGMA quick_check(1)")
            guard try rows.step(), rows.string(at: 0) == "ok" else {
                throw HistoryBackupError.damaged
            }
        } catch StorageError.sqlite(let code, _) where code & 0xff == SQLITE_CORRUPT {
            throw HistoryBackupError.damaged
        }
    }

    static func holdsNothing(_ database: Database) throws -> Bool {
        for table in ["moments", "transcript_segments", "audio_segments", "video_segments", "pins"]
        where try Schema.hasTable(table, in: database) {
            if try database.prepare("SELECT 1 FROM \(table) LIMIT 1").step() { return false }
        }
        return true
    }
}
