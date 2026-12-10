import Foundation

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

    private static func calendarDate(from input: String, _ systemCalendar: Calendar) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = systemCalendar.timeZone
        let parts = input.split(separator: "-", omittingEmptySubsequences: false)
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
