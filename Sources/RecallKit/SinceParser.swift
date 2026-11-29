import Foundation

/// Reads the `--since` value of `recall search`.
///
/// People think in "the last 2 hours" more than in timestamps, so short
/// relative forms come first. Accepted forms:
/// - `30m`, `2h`, `3d`: minutes, hours or days ago
/// - `today`, `yesterday`: midnight at the start of that day
/// - `2026-11-28`: midnight at the start of that date, local time
public enum SinceParser {
    public static func date(
        from text: String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Date? {
        let input = text.trimmingCharacters(in: .whitespaces).lowercased()
        switch input {
        case "today":
            return calendar.startOfDay(for: now)
        case "yesterday":
            let today = calendar.startOfDay(for: now)
            return calendar.date(byAdding: .day, value: -1, to: today)
        default:
            return relativeDate(from: input, now: now) ?? calendarDate(from: input, calendar)
        }
    }

    private static func relativeDate(from input: String, now: Date) -> Date? {
        guard let unit = input.last, let amount = Double(input.dropLast()), amount >= 0 else {
            return nil
        }
        let secondsPerUnit: [Character: Double] = ["m": 60, "h": 3_600, "d": 86_400]
        guard let seconds = secondsPerUnit[unit] else { return nil }
        return now.addingTimeInterval(-amount * seconds)
    }

    private static func calendarDate(from input: String, _ calendar: Calendar) -> Date? {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: input)
    }
}
