import Darwin
import Foundation
import SQLCipher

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

    func keepSafetyCopy(key: Data, now: Date, settled: () throws -> Void = {}) throws {
        guard !hasPendingPurge else { throw HistoryBackupError.deletionUnfinished }
        let (line, schema) = try Self.blamingThisMac {
            try database.locked {
                (try BackupLine.read(from: database), try Schema.version(of: database))
            }
        }
        guard line == nil else { return }
        let name =
            RecallDatabase.fileName + DatabaseUpgrade.backupInfix + DatabaseUpgrade.stamp(now)
        let target = directory.appendingPathComponent(name)
        let journal = URL(fileURLWithPath: fileURL.path + "-wal")
        guard !FileManager.default.fileExists(atPath: target.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        do {
            try Self.blamingThisMac {
                try database.inTransaction {
                    try Self.clone(fileURL, to: target)
                    if FileManager.default.fileExists(atPath: journal.path) {
                        try Self.clone(journal, to: URL(fileURLWithPath: target.path + "-wal"))
                    }
                    try Self.settle(target, key: key)
                }
                try settled()
                let copy = try Database(url: target, key: key)
                guard try Schema.version(of: copy) == schema else {
                    throw HistoryBackupError.incomplete
                }
                try Self.checkWhole(copy)
            }
            try DurableFile.sync(target)
            try DurableFile.sync(directory)
        } catch {
            try? DatabaseUpgrade.removeBackup(named: name, in: directory)
            throw error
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
