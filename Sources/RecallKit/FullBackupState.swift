import Foundation
import RecallStorage

public struct FullBackupState: Codable, Equatable, Sendable {
    public static let fileName = "full-backup.json"
    static let staleAfter: TimeInterval = 3 * 24 * 60 * 60
    static let every: TimeInterval = 24 * 60 * 60
    static let afterFailure: TimeInterval = 60 * 60

    public var id = UUID()
    public var account: String
    public var lockedKeys: Data
    public var turnedOnAt: Date
    public var lastFinishedAt: Date?
    public var failedAt: Date?
    public var problem: String?
    public var driveIsNearlyFull = false
    public var isTurningOff = false
    var isAskedFor: Bool?

    public func isStale(now: Date) -> Bool {
        now.timeIntervalSince(lastFinishedAt ?? turnedOnAt) > Self.staleAfter
    }

    func isDue(now: Date, hasNewDeletions: Bool) -> Bool {
        guard !isTurningOff else { return false }
        if let failedAt, abs(now.timeIntervalSince(failedAt)) < Self.afterFailure { return false }
        guard let lastFinishedAt, !hasNewDeletions, isAskedFor != true else { return true }
        return abs(now.timeIntervalSince(lastFinishedAt)) >= Self.every
    }

    public static func load(in dataDirectory: URL) throws -> FullBackupState? {
        let data: Data
        do {
            data = try Data(contentsOf: url(in: dataDirectory))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    static func change<Result>(
        in dataDirectory: URL,
        _ body: (inout FullBackupState?) throws -> Result
    ) throws -> Result {
        try ProcessLock.fullBackup.held(in: dataDirectory) {
            var state = try load(in: dataDirectory)
            let result = try body(&state)
            let file = url(in: dataDirectory)
            if let state {
                try JSONEncoder().encode(state).write(to: file, options: .atomic)
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o600],
                    ofItemAtPath: file.path
                )
                try DurableFile.sync(file)
            } else if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
            return result
        }
    }

    static func forget(in dataDirectory: URL) throws {
        try ProcessLock.fullBackup.held(in: dataDirectory) {
            let file = url(in: dataDirectory)
            guard FileManager.default.fileExists(atPath: file.path) else { return }
            try FileManager.default.removeItem(at: file)
            try DurableFile.sync(dataDirectory)
        }
    }

    static func isUnreadable(in dataDirectory: URL) -> Bool {
        do {
            _ = try load(in: dataDirectory)
            return false
        } catch {
            return error is DecodingError
        }
    }

    static func removeUnreadable(in dataDirectory: URL) throws {
        try ProcessLock.fullBackup.held(in: dataDirectory) {
            guard isUnreadable(in: dataDirectory) else { return }
            try FileManager.default.removeItem(at: url(in: dataDirectory))
        }
    }

    private static func url(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent(fileName)
    }
}
