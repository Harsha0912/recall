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
    private(set) var deletionIDs: [String: UUID] = [:]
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
        deletionIDs =
            try container.decodeIfPresent([String: UUID].self, forKey: .deletionIDs) ?? [:]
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
        if skipped[day] == .nothingRecorded {
            skipped[day] = nil
        }
        writtenEarly.removeAll { $0 == day }
        if !dayIsOver {
            writtenEarly.append(day)
        }
        if lastFailure?.day == day {
            lastFailure = nil
        }
    }

    public mutating func undelete(_ day: String) {
        if skipped[day] == .deleted {
            skipped[day] = nil
        }
    }

    public mutating func failed(day: String?, message: String, at date: Date) {
        lastFailure = Failure(day: day, message: message, at: date)
    }

    public mutating func deleted(days: [String]) {
        for day in days {
            deletionIDs[day] = UUID()
            skipped[day] = .deleted
            writtenEarly.removeAll { $0 == day }
        }
    }

    public mutating func prune(before day: String) {
        attempts = attempts.filter { $0.key >= day }
        deletionIDs = deletionIDs.filter { $0.key >= day }
        skipped = skipped.filter { $0.key >= day }
        writtenEarly = writtenEarly.filter { $0 >= day }
    }
}

public enum DigestStateFile {
    public static let fileName = "digest-status.json"

    public static func url(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent(fileName)
    }

    public static func read(in dataDirectory: URL) throws -> DigestState {
        do {
            return try AppStatusFile.readJSON(DigestState.self, from: url(in: dataDirectory))
                ?? DigestState()
        } catch {
            throw DigestFailure.stateUnreadable(String(describing: error))
        }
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
            try change(&state)
            try write(state, in: dataDirectory)
            return state
        }
    }
}
