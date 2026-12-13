import Foundation

struct PrivacySkip: Equatable, Sendable {
    static let longestGap: TimeInterval = 10

    private(set) var app: String?
    private var drop: FrameDrop = .frontWindow
    private var lastAt: Date?
    private var day: Date?
    private var skippedOnDay: TimeInterval = 0

    mutating func blocked(
        app: String?,
        at date: Date,
        drop: FrameDrop = .frontWindow,
        calendar: Calendar = .current
    ) {
        let today = calendar.startOfDay(for: date)
        if today != day {
            day = today
            skippedOnDay = 0
            lastAt = lastAt.map { max($0, today) }
        }
        if let lastAt, date > lastAt {
            skippedOnDay += min(date.timeIntervalSince(lastAt), Self.longestGap)
        }
        self.drop = drop
        self.app = app
        lastAt = date
    }

    mutating func allowed() {
        app = nil
        lastAt = nil
    }

    func skippedToday(now: Date, calendar: Calendar = .current) -> TimeInterval {
        day == calendar.startOfDay(for: now) ? skippedOnDay : 0
    }

    func note(now: Date, calendar: Calendar = .current) -> String? {
        guard let lastAt else { return nil }
        let reason = drop.rawValue + (app.map { " (\($0))" } ?? "")
        let seconds = Int(skippedToday(now: now, calendar: calendar))
        let total = seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min"
        let time = lastAt.formatted(
            date: calendar.isDate(lastAt, inSameDayAs: now) ? .omitted : .numeric,
            time: .shortened
        )
        let note = "last frame skipped at \(time), \(reason)"
        return seconds > 0 ? note + ", \(total) skipped today" : note
    }
}
