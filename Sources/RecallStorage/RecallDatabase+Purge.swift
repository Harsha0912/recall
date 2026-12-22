import Darwin
import Foundation

extension RecallDatabase {
    @discardableResult
    public func purgeDeletedContent(textDeleted: Bool = true) throws -> Bool {
        try purgeDeletedContent(textDeleted: textDeleted, beforeClearingNote: {})
    }

    func purgeDeletedContent(textDeleted: Bool, beforeClearingNote: () throws -> Void) throws
        -> Bool
    {
        try database.locked {
            let mark = purgeMark
            let alreadyRewritten = mark?.isEmpty == false && mark == rewrittenMark
            if textDeleted || (hasPendingPurge && !alreadyRewritten) {
                rewrittenMark = nil
                for index in Schema.searchIndexes { try rewriteSearchIndex(index) }
                rewrittenMark = mark
            }
            let statement = try database.prepare("PRAGMA wal_checkpoint(TRUNCATE)")
            guard try statement.step(), statement.int(at: 0) == 0 else { return false }
            try beforeClearingNote()
            if let mark, mark == rewrittenMark {
                try? database.inTransaction {
                    if purgeMark == mark { try FileManager.default.removeItem(at: purgeMarker) }
                }
            }
            return true
        }
    }

    private var purgeMark: Data? { try? Data(contentsOf: purgeMarker) }

    private func rewriteSearchIndex(_ index: String) throws {
        try database.inTransaction {
            try database.execute(
                """
                INSERT INTO \(index)(rowid, text) VALUES (-1, 'a');
                INSERT INTO \(index)(\(index), rowid, text) VALUES ('delete', -1, 'a');
                INSERT INTO \(index)(\(index)) VALUES ('optimize');
                """
            )
        }
    }

    public var hasPendingPurge: Bool {
        FileManager.default.fileExists(atPath: purgeMarker.path)
    }

    public func markPurgePending() throws {
        let written = [Data(UUID().uuidString.utf8), Data()].contains { contents in
            FileManager.default.createFile(
                atPath: purgeMarker.path,
                contents: contents,
                attributes: [.posixPermissions: 0o600]
            )
        }
        guard written else {
            try Data().write(to: purgeMarker)
            throw CocoaError(.fileWriteUnknown)
        }
        try Self.flush(purgeMarker, O_RDONLY)
        try Self.flush(directory, O_EXEC | O_DIRECTORY)
    }

    private static func flush(_ url: URL, _ mode: Int32) throws {
        let file = Darwin.open(url.path, mode)
        guard file >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { Darwin.close(file) }
        guard fcntl(file, F_FULLFSYNC) == 0 || fsync(file) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    @discardableResult
    public func finishPendingPurge() throws -> Bool {
        guard hasPendingPurge, purgeRunning.try() else { return false }
        defer { purgeRunning.unlock() }
        return try purgeDeletedContent(textDeleted: false)
    }
}
