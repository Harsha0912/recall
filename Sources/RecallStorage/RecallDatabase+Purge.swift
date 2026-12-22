import Darwin
import Foundation

extension RecallDatabase {
    @discardableResult
    public func purgeDeletedContent(textDeleted: Bool = true) throws -> Bool {
        try purgeDeletedContent(textDeleted: textDeleted, beforeClearingNote: {})
    }

    func purgeDeletedContent(
        textDeleted: Bool,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime,
        beforeClearingNote: () throws -> Void
    ) throws -> Bool {
        try database.locked {
            nameEmptyNote()
            let mark = purgeMark
            let isNamed = mark?.isEmpty == false
            let owesRewrite = hasPendingPurge && !(isNamed && mark == rewrittenMark)
            let isWaiting = !isNamed && now < unnamedNoteRetry.due
            let rewrites = textDeleted || (owesRewrite && !isWaiting)
            if rewrites {
                rewrittenMark = nil
                if owesRewrite, !isNamed { unnamedNoteRetry.postpone(from: now) }
                for index in Schema.searchIndexes { try rewriteSearchIndex(index) }
                rewrittenMark = mark
            }
            let statement = try database.prepare("PRAGMA wal_checkpoint(TRUNCATE)")
            guard try statement.step(), statement.int(at: 0) == 0 else { return false }
            guard rewrites || !owesRewrite else { return false }
            try beforeClearingNote()
            if let mark, mark == rewrittenMark {
                try? database.inTransaction {
                    if purgeMark == mark { try FileManager.default.removeItem(at: purgeMarker) }
                }
            }
            if !hasPendingPurge { unnamedNoteRetry = UnnamedNoteRetry() }
            return true
        }
    }

    private func nameEmptyNote() {
        guard purgeMark?.isEmpty == true else { return }
        try? database.inTransaction {
            guard purgeMark?.isEmpty == true else { return }
            let note = Darwin.open(purgeMarker.path, O_WRONLY | O_NOFOLLOW | O_CLOEXEC)
            guard note >= 0 else { return }
            defer { Darwin.close(note) }
            let name = Array(UUID().uuidString.utf8)
            _ = Darwin.write(note, name, name.count)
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
        guard written else { throw CocoaError(.fileWriteUnknown) }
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
        try finishPendingPurge(now: ProcessInfo.processInfo.systemUptime)
    }

    func finishPendingPurge(now: TimeInterval) throws -> Bool {
        guard hasPendingPurge, purgeRunning.try() else { return false }
        defer { purgeRunning.unlock() }
        return try purgeDeletedContent(textDeleted: false, now: now, beforeClearingNote: {})
    }
}

struct UnnamedNoteRetry {
    static let firstWait: TimeInterval = 60
    static let longestWait: TimeInterval = 3_600

    private(set) var due: TimeInterval = 0
    private var wait = Self.firstWait

    mutating func postpone(from now: TimeInterval) {
        due = now + wait
        wait = min(wait * 2, Self.longestWait)
    }
}
