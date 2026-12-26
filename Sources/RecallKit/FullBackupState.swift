import Foundation
import RecallStorage
import os

public struct FullBackupState: Codable, Equatable, Sendable {
    public static let fileName = "full-backup.json"
    static let clockSlack: TimeInterval = 5 * 60
    static let staleAfter: TimeInterval = 3 * 24 * 60 * 60
    static let every: TimeInterval = 24 * 60 * 60
    static let afterFailure: TimeInterval = 60 * 60
    static let longestWait: TimeInterval = 24 * 60 * 60

    public var id = UUID()
    public var account: String
    public var lockedKeys: Data
    public var turnedOnAt: Date
    public var lastFinishedAt: Date?
    var lastDoneAt: Date?
    var tryingSince: Date?
    public var failedAt: Date?
    var failures: Int?
    public var olderBackups: [UUID]?
    var settingsHash: Data?
    public var problem: String?
    public var recordingsThrough: Date?
    var datesClearedAt: Date?
    public var recordingsProblem: String?
    public var recordingsMissing: Int?
    var recordingsLine: UUID?
    var recordingsThroughLine: UUID?
    var problemIsRetried: Bool?
    private(set) var stoppedBy: String?
    private(set) var recordingsStoppedBy: String?
    public var driveIsNearlyFull = false
    public var isTurningOff = false
    package var isLeavingCopy: Bool?
    var isAskedFor: Bool?
    var lastFiles: [String: Int64]?
    var missingSince: Date?
    var clipsWithoutWords: Int?
    var sentDeletion: String?
    var deletionProblem: String?
    var deletionProblemIsRetried: Bool?

    private static let unsavedChoices = OSAllocatedUnfairLock<Set<UUID>>(initialState: [])

    package var leavesCopy: Bool {
        isTurningOff && (isLeavingCopy == true || Self.unsavedChoices.withLock { $0.contains(id) })
    }

    static func chooseToLeaveCopy(of id: UUID) {
        _ = unsavedChoices.withLock { $0.insert(id) }
    }

    static func forgetUnsavedChoice(of id: UUID) {
        _ = unsavedChoices.withLock { $0.remove(id) }
    }

    var stop: BackupStop? {
        get { stoppedBy.flatMap { BackupStop(rawValue: $0) } }
        set { stoppedBy = newValue?.rawValue }
    }

    var recordingsStop: BackupStop? {
        get { recordingsStoppedBy.flatMap { BackupStop(rawValue: $0) } }
        set { recordingsStoppedBy = newValue?.rawValue }
    }

    public func completeThrough(now: Date) -> Date? {
        guard let history = Self.past(lastFinishedAt, now: now),
            let recordings = Self.past(recordingsThrough, now: now)
        else { return nil }
        return min(history, recordings)
    }

    public func isStale(now: Date) -> Bool {
        if lastFinishedAt == nil, datesClearedAt != nil { return true }
        guard let last = Self.past(doneAt(now: now) ?? missingSince ?? turnedOnAt, now: now)
        else { return true }
        return now.timeIntervalSince(last) > Self.staleAfter
    }

    func doneAt(now: Date) -> Date? {
        lastFinishedAt.map { max($0, Self.past(lastDoneAt, now: now) ?? $0) }
    }

    func hasTriedTooLong(now: Date) -> Bool {
        guard let since = Self.past(tryingSince, now: now) else { return false }
        return now.timeIntervalSince(since) > Self.staleAfter
    }

    mutating func noteTry(at now: Date) {
        tryingSince = Self.past(tryingSince, now: now) ?? now
    }

    static func past(_ date: Date?, now: Date) -> Date? {
        date.flatMap { $0.timeIntervalSince(now) > clockSlack ? nil : $0 }
    }

    func isAhead(_ date: Date?, now: Date) -> Bool {
        date != nil && Self.past(date, now: now) == nil
    }

    func countsFrom(now: Date) -> Date? {
        let turnedOn = Self.past(missingSince ?? turnedOnAt, now: now)
        guard datesClearedAt != nil || hasDatesAhead(now: now) else { return turnedOn }
        return Self.past(datesClearedAt, now: now).map { max($0, turnedOn ?? $0) }
    }

    func hasDatesAhead(now: Date) -> Bool {
        [lastFinishedAt, recordingsThrough, datesClearedAt].contains { isAhead($0, now: now) }
    }

    func hasCountsAhead(now: Date) -> Bool {
        isAhead(lastDoneAt, now: now) || isAhead(tryingSince, now: now)
    }

    mutating func forgetDatesAhead(now: Date) {
        if isAhead(lastDoneAt, now: now) { lastDoneAt = now }
        if isAhead(tryingSince, now: now) { tryingSince = now }
        guard hasDatesAhead(now: now) else { return }
        datesClearedAt = Self.past(datesClearedAt, now: now) ?? now
        lastFinishedAt = Self.past(lastFinishedAt, now: now)
        recordingsThrough = Self.past(recordingsThrough, now: now)
    }

    mutating func trustDatesAgain() {
        if lastFinishedAt != nil, recordingsThrough != nil { datesClearedAt = nil }
    }

    package static func noticingDatesAhead(in dataDirectory: URL, now: Date) throws
        -> FullBackupState?
    {
        let state = try load(in: dataDirectory)
        guard let state, state.hasDatesAhead(now: now) || state.hasCountsAhead(now: now)
        else { return state }
        let changed = try? change(in: dataDirectory) { state in
            state?.forgetDatesAhead(now: now)
            return state
        }
        return changed ?? state
    }

    static func wait(after failures: Int) -> TimeInterval {
        min(longestWait, afterFailure * pow(2, Double(max(0, failures - 1))))
    }

    func isWaitingAfterFailure(now: Date) -> Bool {
        guard let failedAt else { return false }
        return abs(now.timeIntervalSince(failedAt)) < Self.wait(after: failures ?? 1)
    }

    func isDue(now: Date, hasChanges: Bool) -> Bool {
        guard !isTurningOff else { return false }
        guard !isWaitingAfterFailure(now: now) else { return false }
        guard let last = Self.past(lastFinishedAt, now: now), !hasChanges, isAskedFor != true
        else { return true }
        return now.timeIntervalSince(last) >= Self.every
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

    static func exists(in dataDirectory: URL) -> Bool {
        FileManager.default.fileExists(atPath: url(in: dataDirectory).path)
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
