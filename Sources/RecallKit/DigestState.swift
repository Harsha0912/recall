import Foundation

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
    public var attempts: [String: Int] = [:]
    public var skipped: [String: Skip] = [:]

    public init() {}

    public mutating func written(day: String, at date: Date) {
        if (lastWrittenDay ?? "") <= day {
            lastWrittenDay = day
        }
        lastWrittenAt = date
        skipped[day] = nil
        if lastFailure?.day == day {
            lastFailure = nil
        }
    }

    public mutating func failed(day: String?, message: String, at date: Date) {
        lastFailure = Failure(day: day, message: message, at: date)
    }

    public mutating func deleted(days: [String]) {
        for day in days {
            skipped[day] = .deleted
        }
    }

    public mutating func prune(before day: String) {
        attempts = attempts.filter { $0.key >= day }
        skipped = skipped.filter { $0.key >= day }
    }
}

public enum DigestStateFile {
    public static let fileName = "digest-status.json"

    public static func url(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent(fileName)
    }

    public static func read(in dataDirectory: URL) throws -> DigestState {
        try AppStatusFile.readJSON(DigestState.self, from: url(in: dataDirectory)) ?? DigestState()
    }

    public static func write(_ state: DigestState, in dataDirectory: URL) throws {
        try AppStatusFile.writeJSON(state, to: url(in: dataDirectory))
    }

    @discardableResult
    public static func update(
        in dataDirectory: URL,
        _ change: (inout DigestState) -> Void
    ) throws -> DigestState {
        var state = (try? read(in: dataDirectory)) ?? DigestState()
        change(&state)
        try write(state, in: dataDirectory)
        return state
    }
}
