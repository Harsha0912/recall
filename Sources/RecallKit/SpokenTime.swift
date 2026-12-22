import Foundation

struct SpokenTime: Equatable, Sendable {
    let since: Date
    let until: Date
    let rest: String
    let couldBeText: Bool

    var hasSubject: Bool {
        rest.lowercased().split { !$0.isLetter && !$0.isNumber }
            .contains { !WordShare.fillers.contains(String($0)) }
    }

    func distance(to time: Date) -> TimeInterval {
        max(since.timeIntervalSince(time), time.timeIntervalSince(until), 0)
    }

    func contains(_ time: Date) -> Bool { time >= since && time < until }

    init?(in query: String, now: Date, zone: TimeZone) {
        guard let reader = Reader(query, now: now, zone: zone), let found = reader.read() else {
            return nil
        }
        since = found.window.start
        until = min(found.window.end, max(now, found.window.start.addingTimeInterval(1)))
        couldBeText = found.couldBeText
        rest = reader.words.indices
            .filter { !found.used.contains($0) }
            .map { String(reader.words[$0].shown) }
            .joined(separator: " ")
    }
}

private struct Reader {
    struct Word {
        let shown: Substring
        let key: String
    }

    struct Window {
        var start: Date
        var end: Date
    }

    struct Found {
        var window: Window
        var used: Set<Int>
        var couldBeText = false
    }

    private struct Day {
        var start: Date
        var used: Set<Int>
        var couldBeText = false
    }

    private struct Clock {
        let hour: Int
        let minute: Int
        let sure: Bool
        let used: Set<Int>
    }

    let words: [Word]
    private let now: Date
    private let calendar: Calendar
    private let today: Date

    init?(_ query: String, now: Date, zone: TimeZone) {
        words = query.split(whereSeparator: \.isWhitespace).map { shown in
            let folded = shown.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            var key = folded.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
            if key.hasSuffix("'s") { key = String(key.dropLast(2)) }
            return Word(shown: shown, key: key)
        }
        guard !words.isEmpty, words.count <= 60 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        self.calendar = calendar
        self.now = now
        today = calendar.startOfDay(for: now)
    }

    func read() -> Found? {
        if let day = words.indices.lazy.compactMap({ self.day(at: $0) }).first {
            let clock = words.indices.lazy.compactMap { self.clock(at: $0, besideDay: true) }
                .first { $0.used.isDisjoint(with: day.used) }
            return within(day, clock: clock)
        }
        if let span = words.indices.lazy.compactMap({ self.span(at: $0) }).first { return span }
        guard
            let clock = words.indices.lazy.compactMap({ self.clock(at: $0, besideDay: false) })
                .first
        else { return nil }
        var middle = time(clock, on: today)
        if middle > now { middle = time(clock, on: day(-1)) }
        return Found(window: around(middle), used: leading(clock.used), couldBeText: true)
    }

    private func within(_ day: Day, clock: Clock?) -> Found {
        var found = Found(
            window: Window(start: day.start, end: self.day(1, from: day.start)),
            used: leading(day.used),
            couldBeText: day.couldBeText
        )
        if let part = words.indices.lazy.compactMap({ self.part(at: $0, beside: found.used) }).first
        {
            found.window = Window(
                start: hour(part.hours.lowerBound, on: day.start),
                end: hour(part.hours.upperBound, on: day.start)
            )
            found.used.formUnion(part.used)
            found.couldBeText = false
        }
        if let clock {
            var middle = time(clock, on: day.start)
            if !clock.sure, !(found.window.start...found.window.end).contains(middle) {
                middle = middle.addingTimeInterval(clock.hour < 12 ? 43_200 : -43_200)
            }
            found.window = around(middle)
            found.used.formUnion(leading(clock.used))
            found.couldBeText = false
        }
        return found
    }

    private func key(_ index: Int) -> String? {
        words.indices.contains(index) ? words[index].key : nil
    }

    private func day(at index: Int) -> Day? {
        let last = key(index - 1) == "last"
        switch key(index) {
        case "yesterday":
            if key(index - 1) == "before", key(index - 2) == "day" {
                let article: Set<Int> = key(index - 3) == "the" ? [index - 3] : []
                return Day(start: day(-2), used: article.union([index - 2, index - 1, index]))
            }
            return Day(start: day(-1), used: [index])
        case "today", "tonight":
            if key(index) == "tonight" { return nil }
            let earlier: Set<Int> = key(index - 1) == "earlier" ? [index - 1] : []
            return Day(start: today, used: earlier.union([index]))
        case "ago":
            guard key(index - 1) == "days" || key(index - 1) == "day",
                let count = count(before: index - 1), count.number != "few"
            else { return nil }
            return Day(start: day(-count.value), used: count.used.union([index - 1, index]))
        default: break
        }
        if let name = key(index), let weekday = Self.weekdays[name] {
            let current = calendar.component(.weekday, from: now)
            var back = (current - weekday + 7) % 7
            if back == 0, last { back = 7 }
            var used: Set<Int> = last || key(index - 1) == "this" ? [index - 1, index] : [index]
            if key(index + 1) == "last", key(index + 2) == "week" {
                back =
                    (current - calendar.firstWeekday + 7) % 7 + 7
                    - (weekday - calendar.firstWeekday + 7) % 7
                used.formUnion([index + 1, index + 2])
            }
            let sure = used.count > 1 || key(index - 1) == "on"
            return Day(start: day(-back), used: used, couldBeText: !sure)
        }
        return date(at: index)
    }

    private func date(at index: Int) -> Day? {
        guard let name = key(index) else { return nil }
        let parts = name.split(separator: "-")
        if parts.count == 3, parts[0].count == 4, let year = Int(parts[0]),
            let month = Int(parts[1]), let number = Int(parts[2]),
            let start = start(year: year, month: month, day: number)
        {
            return Day(start: start, used: [index], couldBeText: true)
        }
        guard let month = Self.months[name] else { return nil }
        for beside in [index + 1, key(index - 1) == "of" ? index - 2 : index - 1] {
            guard let number = key(beside).flatMap(Self.dayNumber) else { continue }
            var used = Set(min(index, beside)...max(index, beside))
            if beside < index, key(beside - 1) == "the" { used.insert(beside - 1) }
            let after = max(index, beside) + 1
            if let year = key(after).flatMap(Int.init), (2000...2200).contains(year) {
                guard let start = start(year: year, month: month, day: number) else { return nil }
                return Day(start: start, used: used.union([after]), couldBeText: true)
            }
            let year = calendar.component(.year, from: now)
            for candidate in [year, year - 1] {
                if let start = start(year: candidate, month: month, day: number), start <= now {
                    return Day(start: start, used: used, couldBeText: true)
                }
            }
        }
        return nil
    }

    private func span(at index: Int) -> Found? {
        let used = [index, index + 1]
        func found(_ start: Date, _ end: Date, _ words: [Int] = used) -> Found {
            Found(window: Window(start: start, end: end), used: leading(Set(words)))
        }
        switch (key(index), key(index + 1)) {
        case ("tonight", _):
            return found(hour(17, on: today), day(1), [index])
        case ("last", "night"):
            return found(hour(17, on: day(-1)), hour(6, on: today))
        case ("this", "morning"), ("earlier", "morning"):
            return found(today, hour(12, on: today))
        case ("this", "afternoon"):
            return found(hour(12, on: today), hour(18, on: today))
        case ("this", "evening"):
            return found(hour(17, on: today), day(1))
        case ("this", "week"):
            return found(week(0), day(1))
        case ("last", "week"), ("past", "week"):
            return found(week(-1), key(index) == "last" ? today : day(1))
        case ("this", "month"):
            return found(month(0), day(1))
        case ("last", "month"):
            return found(month(-1), month(0))
        case ("last", "weekend"), ("this", "weekend"), ("the", "weekend"):
            let sinceSaturday = calendar.component(.weekday, from: now) % 7
            let saturday = day(-sinceSaturday)
            return found(saturday, day(2, from: saturday))
        default: break
        }
        if key(index) == "ago", let unit = key(index - 1), let count = count(before: index - 1) {
            let said = count.used.union([index - 1, index])
            let seconds: Double
            switch unit {
            case "minute", "minutes", "min", "mins": seconds = 60
            case "hour", "hours": seconds = 3_600
            case "day", "days":
                return Found(window: Window(start: day(-6), end: day(-1)), used: said)
            case "week", "weeks": seconds = 7 * 86_400
            case "month", "months": seconds = 30 * 86_400
            default: return nil
            }
            let middle = now.addingTimeInterval(-Double(count.value) * seconds)
            let margin = max(seconds, Double(count.value) * seconds / 2)
            return Found(
                window: Window(
                    start: middle.addingTimeInterval(-margin),
                    end: middle.addingTimeInterval(margin)
                ),
                used: said
            )
        }
        if key(index) == "in" || key(index) == "during", let number = key(index + 1),
            let month = Self.months[number], number.count > 2
        {
            let year = calendar.component(.year, from: now)
            for candidate in [year, year - 1] {
                if let start = start(year: candidate, month: month, day: 1), start <= now,
                    let end = calendar.date(byAdding: .month, value: 1, to: start)
                {
                    return found(start, end)
                }
            }
        }
        return nil
    }

    private func part(at index: Int, beside used: Set<Int>) -> (
        hours: ClosedRange<Int>, used: Set<Int>
    )? {
        guard let name = key(index), let hours = Self.parts[name], !used.contains(index) else {
            return nil
        }
        if used.contains(index - 1) || used.contains(index + 1) { return (hours, [index]) }
        if key(index - 1) == "the", key(index - 2) == "in" {
            return (hours, [index - 2, index - 1, index])
        }
        if key(index - 1) == "at", name == "night" { return (hours, [index - 1, index]) }
        return nil
    }

    private func clock(at index: Int, besideDay: Bool) -> Clock? {
        guard let name = key(index) else { return nil }
        if name == "noon" { return Clock(hour: 12, minute: 0, sure: true, used: [index]) }
        if name == "midnight" { return Clock(hour: 0, minute: 0, sure: true, used: [index]) }
        var digits = name.replacingOccurrences(of: ".", with: "")
        var used: Set<Int> = [index]
        var half: String?
        for ending in ["am", "pm"] {
            if digits.hasSuffix(ending) {
                digits = String(digits.dropLast(2))
                half = ending
            } else if key(index + 1)?.replacingOccurrences(of: ".", with: "") == ending {
                half = ending
                used.insert(index + 1)
            }
        }
        let parts = digits.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), (1...2).contains(parts[0].count),
            var hour = Int(parts[0]), (0...23).contains(hour)
        else { return nil }
        var minute = 0
        if parts.count == 2 {
            guard parts[1].count == 2, let value = Int(parts[1]), (0...59).contains(value) else {
                return nil
            }
            minute = value
        }
        if key(index + 1) == "o'clock" { used.insert(index + 1) }
        if let half {
            guard (1...12).contains(hour) else { return nil }
            hour = hour % 12 + (half == "pm" ? 12 : 0)
            return Clock(hour: hour, minute: minute, sure: true, used: used)
        }
        if parts.count == 1, used.count == 1 {
            guard (1...12).contains(hour), let lead = key(index - 1), Self.nearly.contains(lead),
                besideDay || key(index + 1).map(Self.canFollowClock) ?? true
            else { return nil }
        }
        guard hour <= 12, hour > 0 else {
            return Clock(hour: hour, minute: minute, sure: true, used: used)
        }
        let afternoon = hour < 7
        return Clock(
            hour: afternoon ? hour + 12 : hour,
            minute: minute,
            sure: false,
            used: used
        )
    }

    private func count(before index: Int) -> (value: Int, number: String, used: Set<Int>)? {
        var at = index - 1
        var used: Set<Int> = [at]
        if key(at) == "of" {
            at -= 1
            used.insert(at)
        }
        guard let number = key(at), let value = Int(number) ?? Self.numbers[number],
            (1...400).contains(value)
        else { return nil }
        if number == "few" || number == "couple", key(at - 1) == "a" { used.insert(at - 1) }
        return (value, number, used)
    }

    private func leading(_ used: Set<Int>) -> Set<Int> {
        guard let first = used.min(), let lead = key(first - 1), Self.leads.contains(lead) else {
            return used
        }
        let all = used.union([first - 1])
        if Self.nearly.contains(lead), key(first - 2) == "at" || key(first - 2) == "from" {
            return all.union([first - 2])
        }
        return all
    }

    private func around(_ middle: Date) -> Window {
        Window(start: middle.addingTimeInterval(-3_600), end: middle.addingTimeInterval(3_600))
    }

    private func time(_ clock: Clock, on day: Date) -> Date {
        calendar.date(bySettingHour: clock.hour, minute: clock.minute, second: 0, of: day) ?? day
    }

    private func hour(_ value: Int, on day: Date) -> Date {
        let start = value >= 24 ? self.day(1, from: day) : day
        return calendar.date(bySettingHour: value % 24, minute: 0, second: 0, of: start) ?? start
    }

    private func day(_ offset: Int, from start: Date? = nil) -> Date {
        let start = start ?? today
        return calendar.date(byAdding: .day, value: offset, to: start) ?? start
    }

    private func week(_ offset: Int) -> Date {
        let start = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? day(-7)
        return day(offset * 7, from: start)
    }

    private func month(_ offset: Int) -> Date {
        let start = calendar.dateInterval(of: .month, for: now)?.start ?? day(-30)
        return calendar.date(byAdding: .month, value: offset, to: start) ?? start
    }

    private func start(year: Int, month: Int, day: Int) -> Date? {
        guard (1...12).contains(month), (1...31).contains(day),
            let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
            calendar.component(.day, from: date) == day
        else { return nil }
        return date
    }

    private static func dayNumber(_ word: String) -> Int? {
        let digits =
            ["st", "nd", "rd", "th"].contains(String(word.suffix(2)))
            ? String(word.dropLast(2)) : word
        guard digits.count <= 2, let number = Int(digits), (1...31).contains(number) else {
            return nil
        }
        return number
    }

    private static func canFollowClock(_ word: String) -> Bool {
        WordShare.fillers.contains(word) || weekdays[word] != nil || parts[word] != nil
            || ["yesterday", "today", "last", "ish", "while", "during"].contains(word)
    }

    private static let nearly: Set<String> = ["around", "at", "about", "near", "roughly", "by"]
    private static let leads: Set<String> = nearly.union(["on", "from", "in", "during", "of"])
    private static let numbers = [
        "a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
        "seven": 7, "eight": 8, "nine": 9, "ten": 10, "couple": 2, "few": 3,
    ]
    private static let parts: [String: ClosedRange<Int>] = [
        "morning": 5...12, "afternoon": 12...18, "evening": 17...24, "night": 18...28,
    ]
    private static let weekdays: [String: Int] = {
        let names = [
            "sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday",
        ]
        return Dictionary(uniqueKeysWithValues: zip(names, 1...7))
    }()
    private static let months: [String: Int] = {
        let names = [
            "january", "february", "march", "april", "may", "june", "july", "august",
            "september", "october", "november", "december",
        ]
        var all = Dictionary(uniqueKeysWithValues: zip(names, 1...12))
        for (name, number) in zip(names, 1...12) { all[String(name.prefix(3))] = number }
        all["sept"] = 9
        return all
    }()
}
