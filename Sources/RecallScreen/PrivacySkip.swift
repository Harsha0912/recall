import Foundation

struct PrivacySkip: Equatable, Sendable {
    static let longestGap: TimeInterval = 10

    private(set) var app: String?
    private(set) var since: Date?
    private var lastAt: Date?
    private var day: Date?
    private var skippedOnDay: TimeInterval = 0

    mutating func blocked(app: String?, at date: Date, calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: date)
        if today != day {
            day = today
            skippedOnDay = 0
            lastAt = since == nil ? nil : max(lastAt ?? today, today)
        }
        if let lastAt, date > lastAt {
            skippedOnDay += min(date.timeIntervalSince(lastAt), Self.longestGap)
        }
        if since == nil {
            since = date
        }
        self.app = app
        lastAt = date
    }

    mutating func allowed() {
        app = nil
        since = nil
        lastAt = nil
    }

    func skippedToday(now: Date, calendar: Calendar = .current) -> TimeInterval {
        day == calendar.startOfDay(for: now) ? skippedOnDay : 0
    }

    func note(now: Date, calendar: Calendar = .current) -> String? {
        guard let since else { return nil }
        let window =
            app.map { "a private or blocked window of \($0)" } ?? "a private or blocked window"
        let seconds = Int(skippedToday(now: now, calendar: calendar))
        let total = seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min"
        let start = since.formatted(date: .omitted, time: .shortened)
        return
            "skipping frames while \(window) is in front, since \(start) (\(total) skipped today)"
    }
}
