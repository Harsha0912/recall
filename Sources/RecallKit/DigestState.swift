import Foundation
import RecallStorage

public struct DigestState: Codable, Equatable, Sendable {
    public struct Failure: Codable, Equatable, Sendable {
        public var day: String?
        public var message: String
        public var at: Date

        public init(day: String?, message: String, at: Date) {
            self.day = day
            self.message = message
            self.at = at
        }
    }

    public enum Skip: String, Codable, Sendable {
        case nothingRecorded = "nothing recorded"
        case deleted = "deleted by you"
        case unverified = "cannot verify early digest inputs"
    }

    public static let keptDays = 30

    public var lastWrittenDay: String?
    public var lastWrittenAt: Date?
    public var lastFailure: Failure?
    public var downloadFraction: Double?
    public var downloadFailures = 0
    public var downloadFailedAt: Date?
    public var attempts: [String: Int] = [:]
    public var skipped: [String: Skip] = [:]
    struct Pending: Codable, Equatable, Sendable {
        let id: UUID
        let day: String
        let interval: DateInterval
        var mayClearDeletion: Bool?
        var deletionID: UUID?
        var sourceStart: Double?
        var sourceEnd: Double?

        var coverage: DateInterval {
            DateInterval(
                start: min(
                    interval.start,
                    sourceStart.map(Date.init(timeIntervalSinceReferenceDate:)) ?? interval.start
                ),
                end: max(
                    interval.end,
                    sourceEnd.map(Date.init(timeIntervalSinceReferenceDate:)) ?? interval.end
                )
            )
        }
    }

    struct EarlyInputs: Codable, Equatable, Sendable {
        let moments: Int
        let transcripts: Int
        let fingerprint: Data
    }

    var earlyInputs: [String: EarlyInputs] = [:]
    var pending: Pending?
    public var writtenEarly: [String] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        lastWrittenDay = try container.decodeIfPresent(String.self, forKey: .lastWrittenDay)
        lastWrittenAt = try container.decodeIfPresent(Date.self, forKey: .lastWrittenAt)
        lastFailure = try container.decodeIfPresent(Failure.self, forKey: .lastFailure)
        downloadFraction = try container.decodeIfPresent(Double.self, forKey: .downloadFraction)
        downloadFailures = try container.decodeIfPresent(Int.self, forKey: .downloadFailures) ?? 0
        downloadFailedAt = try container.decodeIfPresent(Date.self, forKey: .downloadFailedAt)
        attempts = try container.decodeIfPresent([String: Int].self, forKey: .attempts) ?? [:]
        skipped = try container.decodeIfPresent([String: Skip].self, forKey: .skipped) ?? [:]
        pending = try container.decodeIfPresent(Pending.self, forKey: .pending)
        earlyInputs =
            try container.decodeIfPresent([String: EarlyInputs].self, forKey: .earlyInputs) ?? [:]
        writtenEarly = try container.decodeIfPresent([String].self, forKey: .writtenEarly) ?? []
    }

    public func isDeleted(_ day: String) -> Bool {
        skipped[day] == .deleted
    }

    public mutating func written(day: String, at date: Date, dayIsOver: Bool = true) {
        if (lastWrittenDay ?? "") <= day {
            lastWrittenDay = day
        }
        lastWrittenAt = date
        if skipped[day] != .deleted {
            skipped[day] = nil
        }
        finishEarlyDay(day)
        if !dayIsOver {
            writtenEarly.append(day)
        }
        if lastFailure?.day == day {
            lastFailure = nil
        }
    }

    mutating func finishEarlyDay(_ day: String) {
        writtenEarly.removeAll { $0 == day }
        earlyInputs[day] = nil
    }

    public mutating func undelete(_ day: String) {
        if skipped[day] == .deleted {
            skipped[day] = nil
        }
    }

    public mutating func failed(day: String?, message: String, at date: Date) {
        lastFailure = Failure(day: day, message: message, at: date)
    }

    public mutating func deleted(days: [String], overlapping range: DateInterval? = nil) {
        if let pending, days.contains(pending.day) {
            if let range, pending.coverage.start >= range.end || pending.coverage.end <= range.start
            {
                self.pending?.mayClearDeletion = false
            } else {
                self.pending = nil
            }
        }
        for day in days {
            skipped[day] = .deleted
            finishEarlyDay(day)
        }
    }

    public mutating func downloadSucceeded() {
        downloadFraction = nil
        downloadFailures = 0
        downloadFailedAt = nil
        if lastFailure?.day == nil { lastFailure = nil }
    }

    public mutating func prune(before day: String) {
        attempts = attempts.filter { $0.key >= day }
        skipped = skipped.filter { $0.value == .deleted || $0.key >= day }
        earlyInputs = earlyInputs.filter { $0.key >= day }
        writtenEarly = writtenEarly.filter { $0 >= day }
    }
}

public enum DigestStateFile {
    public static let fileName = "digest-status.json"

    public static func url(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent(fileName)
    }

    static func status(in dataDirectory: URL) throws -> DigestState {
        do {
            return try AppStatusFile.readJSON(DigestState.self, from: url(in: dataDirectory))
                ?? DigestState()
        } catch {
            throw DigestFailure.stateUnreadable(String(describing: error))
        }
    }

    private static func deletionsURL(in directory: URL) -> URL {
        directory.appendingPathComponent("digest-deletions.json")
    }

    static func deletions(in directory: URL) throws -> [String: UUID] {
        let file = deletionsURL(in: directory)
        do {
            return try JSONDecoder().decode([String: UUID].self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            return [:]
        } catch {
            throw DigestFailure.deletionsUnreadable(String(describing: error))
        }
    }

    static func recordDeletion(
        days: Set<String>,
        in directory: URL,
        state: inout DigestState
    ) throws {
        guard !days.isEmpty else { return }
        var identifiers = try deletions(in: directory)
        for day in days {
            identifiers[day] = UUID()
        }
        if let pending = state.pending, days.contains(pending.day) {
            state.pending?.deletionID = identifiers[pending.day]
        }
        try AppStatusFile.writeJSON(identifiers, to: deletionsURL(in: directory))
    }

    static func clearDeletion(day: String, in directory: URL) throws {
        var identifiers = try deletions(in: directory)
        guard identifiers.removeValue(forKey: day) != nil else { return }
        try AppStatusFile.writeJSON(identifiers, to: deletionsURL(in: directory))
    }

    public static func read(in dataDirectory: URL) throws -> DigestState {
        var state = try status(in: dataDirectory)
        let identifiers = try deletions(in: dataDirectory)
        for day in identifiers.keys { state.skipped[day] = .deleted }
        if let pending = state.pending, pending.deletionID != identifiers[pending.day] {
            state.pending = nil
        }
        return state
    }

    public static func write(_ state: DigestState, in dataDirectory: URL) throws {
        try AppStatusFile.writeJSON(state, to: url(in: dataDirectory))
    }

    public static func locked<Result>(
        in dataDirectory: URL,
        _ body: () throws -> Result
    ) throws -> Result {
        try ProcessLock.digestState.held(in: dataDirectory, body)
    }

    @discardableResult
    public static func update(
        in dataDirectory: URL,
        _ change: (inout DigestState) throws -> Void
    ) throws -> DigestState {
        try locked(in: dataDirectory) {
            var state = try read(in: dataDirectory)
            let previous = state.skipped
            try change(&state)
            let newlyDeleted = state.skipped.compactMap { day, skip in
                skip == .deleted && previous[day] != .deleted ? day : nil
            }
            try recordDeletion(days: Set(newlyDeleted), in: dataDirectory, state: &state)
            try write(state, in: dataDirectory)
            return state
        }
    }
}

struct DigestCleanup: Codable {
    struct Entry: Codable {
        let requestedStart: Double
        let requestedEnd: Double
        let expandedStart: Double
        let expandedEnd: Double
        let generation: UInt64
        let needsPlainFolder: Bool
        let plainIdentity: Data?

        func matches(_ request: DateInterval) -> Bool {
            requestedEnd == request.end.timeIntervalSinceReferenceDate
                && (request.end == .distantFuture
                    || requestedStart == request.start.timeIntervalSinceReferenceDate)
        }

        func matchesPlainFolder(_ identity: Data?) -> Bool {
            needsPlainFolder && identity != nil && plainIdentity == identity
        }

        func covers(_ interval: DateInterval, writtenAt revision: UInt64) -> Bool {
            revision < generation && interval.start.timeIntervalSinceReferenceDate < expandedEnd
                && interval.end.timeIntervalSinceReferenceDate > expandedStart
        }
    }

    private(set) var generation: UInt64 = 0
    private var entries: [Entry] = []
    private struct Export: Codable, Equatable {
        let identity: Data
        let day: String
        let start: Double
        let end: Double
        let generation: UInt64
    }

    private var exports: [Export]?

    var hasExports: Bool { exports?.isEmpty == false }

    mutating func publishExport(
        identity: Data,
        day: String,
        coverage: DateInterval,
        in directory: URL,
        publish: () throws -> Void
    ) throws {
        let export = Export(
            identity: identity,
            day: day,
            start: coverage.start.timeIntervalSinceReferenceDate,
            end: coverage.end.timeIntervalSinceReferenceDate,
            generation: generation
        )
        let previous = exports ?? []
        if !previous.contains(export) {
            exports = previous + [export]
            try AppStatusFile.writeJSON(self, to: Self.file(in: directory))
        }
        try publish()
        let current = previous.filter { $0.identity != identity || $0.day != day } + [export]
        if current != exports {
            exports = current
            try AppStatusFile.writeJSON(self, to: Self.file(in: directory))
        }
    }

    private static func file(in directory: URL) -> URL {
        directory.appendingPathComponent("digest-cleanup.json")
    }

    static func read(in directory: URL) throws -> Self {
        do {
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file(in: directory)))
        } catch CocoaError.fileReadNoSuchFile {
            return Self()
        } catch {
            throw DigestFailure.cleanupUnreadable("Unreadable or invalid data")
        }
    }

    func pending(for request: DateInterval) -> [Entry] {
        entries.filter { $0.matches(request) }
    }

    mutating func remember(
        _ range: DateInterval,
        for request: DateInterval,
        in directory: URL
    ) throws {
        let destinations = Set(
            (exports ?? []).compactMap { export -> Data? in
                guard export.start < range.end.timeIntervalSinceReferenceDate,
                    export.end > range.start.timeIntervalSinceReferenceDate
                else {
                    return nil
                }
                return export.identity
            }
        )
        guard !destinations.isEmpty || range != request || request.end == .distantFuture else {
            return
        }
        guard generation < UInt64.max else { throw DigestFailure.cleanupUnreadable("Overflow") }
        generation += 1
        let targets: [Data?] = destinations.isEmpty ? [nil] : destinations.map { $0 }
        for target in targets {
            entries.append(
                Entry(
                    requestedStart: request.start.timeIntervalSinceReferenceDate,
                    requestedEnd: request.end.timeIntervalSinceReferenceDate,
                    expandedStart: range.start.timeIntervalSinceReferenceDate,
                    expandedEnd: range.end.timeIntervalSinceReferenceDate,
                    generation: generation,
                    needsPlainFolder: target != nil,
                    plainIdentity: target
                )
            )
        }
        try AppStatusFile.writeJSON(self, to: Self.file(in: directory))
    }

    mutating func finish(_ request: DateInterval, plainIdentity: Data?, in directory: URL) throws {
        let completed = pending(for: request).filter { $0.matchesPlainFolder(plainIdentity) }
        exports?.removeAll { export in
            export.identity == plainIdentity
                && completed.contains {
                    export.generation < $0.generation && export.start < $0.expandedEnd
                        && export.end > $0.expandedStart
                }
        }
        entries.removeAll {
            $0.matches(request) && (!$0.needsPlainFolder || $0.matchesPlainFolder(plainIdentity))
        }
        try AppStatusFile.writeJSON(self, to: Self.file(in: directory))
    }

    func warnings(for request: DateInterval, current: Data?) -> [String] {
        let outstanding = pending(for: request).filter(\.needsPlainFolder)
        var warnings: [String] = []
        if outstanding.contains(where: { $0.plainIdentity == nil }) {
            warnings.append(
                "Plain text may remain. Recall cannot identify the original export folder. "
                    + "Check previous export folders manually and remove any unwanted digest copies."
            )
        }
        let missing = Set(outstanding.compactMap(\.plainIdentity)).filter { $0 != current }
        if !missing.isEmpty {
            let folders =
                missing.count == 1
                ? "one previous export folder" : "\(missing.count) previous export folders"
            warnings.append(
                "Plain text may remain in \(folders). "
                    + "Restore each original digest folder in settings and retry the same deletion for each."
            )
        }
        return warnings
    }
}
