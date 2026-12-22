import Foundation

public enum SinceParser {
    public static let displayFormat = "yyyy-MM-dd HH:mm:ss"

    public static func date(
        from text: String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Date? {
        var input = text.trimmingCharacters(in: .whitespaces).lowercased()
        let saysAgo = input.hasSuffix(" ago")
        if saysAgo {
            input = String(input.dropLast(4)).trimmingCharacters(in: .whitespaces)
        }
        switch input {
        case "today":
            return calendar.startOfDay(for: now)
        case "yesterday":
            let today = calendar.startOfDay(for: now)
            return calendar.date(byAdding: .day, value: -1, to: today)
        default:
            return relativeDate(from: input, now: now) ?? calendarDate(from: input, calendar)
                ?? clockTime(from: input, now: now, calendar)
                ?? (saysAgo ? nil : namedDayTime(from: input, now: now, calendar))
        }
    }

    private static func namedDayTime(
        from input: String,
        now: Date,
        _ calendar: Calendar
    ) -> Date? {
        let words = input.split(separator: " ", omittingEmptySubsequences: false)
        guard words.count == 2, ["today", "yesterday"].contains(words[0]),
            let time = numbers(in: words[1], separator: ":", widths: [1, 2], [2, 2]),
            time[0] < 24, time[1] < 60,
            let day = date(from: String(words[0]), now: now, calendar: calendar)
        else {
            return nil
        }
        var wanted = calendar.dateComponents([.era, .year, .month, .day], from: day)
        wanted.hour = time[0]
        wanted.minute = time[1]
        guard let found = calendar.date(from: wanted) else { return nil }
        let back = calendar.dateComponents([.day, .hour, .minute], from: found)
        guard back.day == wanted.day, back.hour == time[0], back.minute == time[1] else {
            return nil
        }
        return found
    }

    private static func clockTime(
        from input: String,
        now: Date,
        _ calendar: Calendar
    ) -> Date? {
        guard let time = numbers(in: Substring(input), separator: ":", widths: [1, 2], [2, 2]),
            time[0] < 24, time[1] < 60
        else {
            return nil
        }
        return calendar.nextDate(
            after: now.addingTimeInterval(1),
            matching: DateComponents(hour: time[0], minute: time[1], second: 0),
            matchingPolicy: .nextTime,
            direction: .backward
        )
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
        let halves = input.split(separator: " ", omittingEmptySubsequences: false)
        let clock = halves.count == 2 ? halves[1] : "00:00"
        guard halves.count <= 2,
            let day = numbers(in: halves[0], separator: "-", widths: [4, 2, 2]),
            let time = numbers(in: clock, separator: ":", widths: [2, 2], [2, 2, 2])
        else {
            return nil
        }
        let wanted = DateComponents(
            year: day[0],
            month: day[1],
            day: day[2],
            hour: time[0],
            minute: time[1],
            second: time.count == 3 ? time[2] : 0
        )
        guard let date = calendar.date(from: wanted) else {
            return nil
        }
        let back = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: date
        )
        let sameDay =
            back.year == wanted.year && back.month == wanted.month && back.day == wanted.day
        let sameClock =
            back.hour == wanted.hour && back.minute == wanted.minute && back.second == wanted.second
        guard sameDay, halves.count == 1 || sameClock else {
            return nil
        }
        return date
    }

    private static func numbers(
        in text: Substring,
        separator: Character,
        widths: [Int]...
    ) -> [Int]? {
        let parts = text.split(separator: separator, omittingEmptySubsequences: false)
        guard widths.contains(parts.map(\.count)),
            parts.allSatisfy({ part in part.allSatisfy({ "0123456789".contains($0) }) })
        else {
            return nil
        }
        return parts.compactMap { Int($0) }
    }
}
