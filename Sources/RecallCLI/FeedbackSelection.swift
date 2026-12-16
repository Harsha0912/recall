import Foundation

struct FeedbackSelection: Equatable, Sendable {
    static let longest: TimeInterval = 15

    let from: Date
    let at: Date
    let until: Date

    init(from: Date, at: Date, until: Date) throws {
        guard from <= at, at < until else {
            throw FeedbackRequestError("Times must satisfy --from <= --at < --until.")
        }
        guard until.timeIntervalSince(from) <= Self.longest else {
            throw FeedbackRequestError(
                "A preview covers at most 15 seconds. Choose a narrower range inside the mark."
            )
        }
        self.from = from
        self.at = at
        self.until = until
    }

    init(from: String, at: String, until: String) throws {
        try self.init(
            from: try UTCInstant.parse(from, option: "--from"),
            at: try UTCInstant.parse(at, option: "--at"),
            until: try UTCInstant.parse(until, option: "--until")
        )
    }

    func contains(_ interval: DateInterval) -> Bool {
        from <= interval.start && interval.end <= until
    }

    func offset(_ date: Date) -> TimeInterval {
        date.timeIntervalSince(from)
    }
}

struct FeedbackRequestError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

enum UTCInstant {
    nonisolated(unsafe) private static let pattern =
        #/^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(\.\d{1,9})?Z$/#

    static func parse(_ text: String, option: String) throws -> Date {
        guard let date = date(from: text) else {
            throw FeedbackRequestError(
                "Cannot read \(option) \(text). Use UTC ISO 8601, such as 2026-12-15T20:14:03.250Z."
            )
        }
        return date
    }

    static func date(from text: String) -> Date? {
        guard let match = text.wholeMatch(of: pattern),
            let year = Int(match.1), let month = Int(match.2), let day = Int(match.3),
            let hour = Int(match.4), let minute = Int(match.5), let second = Int(match.6)
        else { return nil }
        let wanted = DateComponents(
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        )
        guard let whole = calendar.date(from: wanted),
            calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: whole)
                == wanted
        else { return nil }
        let fraction = match.7.flatMap { Double("0" + $0) } ?? 0
        return whole.addingTimeInterval(fraction)
    }

    static func text(_ date: Date) -> String {
        let milliseconds = Int((date.timeIntervalSince1970 * 1_000).rounded())
        let whole = Date(timeIntervalSince1970: TimeInterval(milliseconds.floorDiv(1_000)))
        let parts = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: whole
        )
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ",
            parts.year ?? 0,
            parts.month ?? 0,
            parts.day ?? 0,
            parts.hour ?? 0,
            parts.minute ?? 0,
            parts.second ?? 0,
            milliseconds.floorMod(1_000)
        )
    }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        return calendar
    }
}

extension Int {
    fileprivate func floorDiv(_ divisor: Int) -> Int {
        (self - floorMod(divisor)) / divisor
    }

    fileprivate func floorMod(_ divisor: Int) -> Int {
        ((self % divisor) + divisor) % divisor
    }
}
