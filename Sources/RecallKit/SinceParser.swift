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
        // Only digits and a decimal point. Double() alone also reads "inf", "1e400" and "0x10".
        // A very long run of digits still overflows to infinity, either here or once it is
        // turned into seconds, so check the seconds.
        let number = input.dropLast()
        guard let unit = input.last, number.allSatisfy({ "0123456789.".contains($0) }),
            let amount = Double(number)
        else {
            return nil
        }
        let secondsPerUnit: [Character: Double] = ["m": 60, "h": 3_600, "d": 86_400]
        guard let seconds = secondsPerUnit[unit], (amount * seconds).isFinite else { return nil }
        return now.addingTimeInterval(-amount * seconds)
    }

    /// Reads `YYYY-MM-DD` strictly. `2026-02-31` is an error, not March 3rd.
    ///
    /// A date formatter rolls impossible days over into the next month, so we
    /// build the date from its parts and check that the parts come back the same.
    ///
    /// `YYYY-MM-DD` is always a Gregorian date, whatever calendar the system
    /// uses. In the Buddhist calendar 2026 is the year 2569, so reading the
    /// parts with the system calendar would land centuries off. We keep only
    /// the caller's time zone, so midnight is still local midnight.
    private static func calendarDate(from input: String, _ systemCalendar: Calendar) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = systemCalendar.timeZone
        let parts = input.split(separator: "-", omittingEmptySubsequences: false)
        // Int() alone also reads a leading "+", so "+026" would be the year 26.
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
            parts.allSatisfy({ part in part.allSatisfy({ "0123456789".contains($0) }) }),
            let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2])
        else {
            return nil
        }
        let wanted = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: wanted) else {
            return nil
        }
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        guard back.year == year, back.month == month, back.day == day else {
            return nil
        }
        return date
    }
}
