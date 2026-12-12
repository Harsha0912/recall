import Foundation
import RecallCore
import RecallKit
import Testing

private let zoneNames = [
    "UTC", "America/New_York", "Europe/London", "America/Sao_Paulo", "Australia/Lord_Howe",
    "Asia/Tehran", "Asia/Kolkata", "Pacific/Chatham", "America/St_Johns", "Pacific/Apia",
]

private let calendarIdentifiers: [Calendar.Identifier] = [
    .gregorian, .iso8601, .buddhist, .japanese, .hebrew, .islamic, .islamicCivil,
    .islamicUmmAlQura, .persian, .chinese, .coptic, .ethiopicAmeteMihret, .indian,
    .republicOfChina,
]

private func generator(_ seed: UInt64) -> SeededGenerator {
    SeededGenerator(seed: seed &* 0x9E37_79B9_7F4A_7C15)
}

private func systemCalendar(using rng: inout SeededGenerator) -> Calendar {
    var calendar = Calendar(
        identifier: calendarIdentifiers.randomElement(using: &rng) ?? .gregorian
    )
    let name = zoneNames.randomElement(using: &rng) ?? "UTC"
    calendar.timeZone = TimeZone(identifier: name) ?? calendar.timeZone
    return calendar
}

private func printer(_ format: String, _ zone: TimeZone) -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = zone
    formatter.dateFormat = format
    return formatter
}

private func printedText(using rng: inout SeededGenerator) -> String {
    let seconds = Double(Int.random(in: 0...4_102_444_800, using: &rng))
    let format = Bool.random(using: &rng) ? SinceParser.displayFormat : "yyyy-MM-dd"
    return printer(format, TimeZone(identifier: "UTC") ?? .current)
        .string(from: Date(timeIntervalSince1970: seconds))
}

@Test(arguments: 1...200)
func sinceParserReadsBackEveryPrintedDayAndTime(seed: UInt64) {
    var rng = generator(seed)
    let calendar = systemCalendar(using: &rng)
    let zone = calendar.timeZone
    let start = Date(
        timeIntervalSince1970: Double(Int.random(in: -2_208_988_800...7_258_118_400, using: &rng))
    )
    let transition = zone.nextDaylightSavingTimeTransition(after: start) ?? start
    let offset = Double(Int.random(in: -7_200...7_200, using: &rng))
    let date = Bool.random(using: &rng) ? start : transition.addingTimeInterval(offset)
    let clock = printer(SinceParser.displayFormat, zone)
    let day = printer("yyyy-MM-dd", zone)
    var gregorian = Calendar(identifier: .gregorian)
    gregorian.timeZone = zone
    let context = "\(date.timeIntervalSince1970) \(zone.identifier) \(calendar.identifier)"

    let time = clock.string(from: date)
    let readTime = SinceParser.date(from: time, calendar: calendar)
    #expect(readTime.map(clock.string(from:)) == time, "\(time) \(context)")

    let before = transition.addingTimeInterval(-1)
    let shifted = printer(
        SinceParser.displayFormat,
        TimeZone(secondsFromGMT: zone.secondsFromGMT(for: before)) ?? zone
    )
    let wall = shifted.string(from: date)
    let readWall = SinceParser.date(from: wall, calendar: calendar)
    #expect(readWall.map(clock.string(from:)) ?? wall == wall, "\(wall) \(context)")

    let text = day.string(from: date)
    let readDay = SinceParser.date(from: text, calendar: calendar)
    #expect(readDay == gregorian.startOfDay(for: date), "\(text) \(context)")
}

@Test(arguments: 1...200)
func sinceParserRejectsDaysThatDoNotExist(seed: UInt64) {
    var rng = generator(seed)
    let calendar = systemCalendar(using: &rng)
    let year = Int.random(in: 1600...9999, using: &rng)
    let month = Int.random(in: 0...13, using: &rng)
    let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
    let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
    let length = (1...12).contains(month) ? lengths[month - 1] : -1
    let day = Bool.random(using: &rng) ? 0 : Int.random(in: (length + 1)...99, using: &rng)
    let clock = Bool.random(using: &rng) ? "" : " 12:00:00"
    let text = String(format: "%04d-%02d-%02d", year, month, day) + clock

    #expect(
        SinceParser.date(from: text, calendar: calendar) == nil,
        "\(text) \(calendar.identifier)"
    )
}

@Test(arguments: 1...200)
func sinceParserRejectsAnyNonDigitInADatePart(seed: UInt64) {
    var rng = generator(seed)
    let calendar = systemCalendar(using: &rng)
    var characters = Array(printedText(using: &rng))
    let digits = characters.indices.filter { characters[$0].isNumber }
    let index = digits.randomElement(using: &rng) ?? 0
    characters[index] = Array("+-. xe:/_١１").randomElement(using: &rng) ?? "+"
    let text = String(characters)

    #expect(SinceParser.date(from: text, calendar: calendar) == nil, "\(text)")
}

@Test(arguments: 1...200)
func sinceParserReadsOnlyPlainDecimalAmounts(seed: UInt64) {
    var rng = generator(seed)
    let now = Date(timeIntervalSince1970: 1_000_000_000)
    let units: [(Character, Double)] = [("m", 60), ("h", 3_600), ("d", 86_400)]
    let (unit, perUnit) = units.randomElement(using: &rng) ?? ("h", 3_600)
    let length = Int.random(in: 1...(Bool.random(using: &rng) ? 6 : 400), using: &rng)
    let digits = String((0..<length).map { _ in "0123456789".randomElement(using: &rng) ?? "0" })
    let number = Bool.random(using: &rng) ? digits : digits + "." + digits.prefix(3)
    let seconds = Double(number).map { $0 * perUnit }.flatMap { $0.isFinite ? $0 : nil }
    let plain = number + String(unit)
    #expect(
        SinceParser.date(from: plain, now: now) == seconds.map { now.addingTimeInterval(-$0) },
        "\(plain)"
    )

    let junk = [
        "+", "-", "e", "E", "e5", "e-3", "0x", "0X", "x", "inf", "INF", "nan", "NaN", "_", ",",
    ]
    let piece = junk.randomElement(using: &rng) ?? "+"
    let bad = [piece + number, number + piece, piece].randomElement(using: &rng) ?? piece
    let text = bad + String(unit)
    #expect(SinceParser.date(from: text, now: now) == nil, "\(text)")
}

@Test(arguments: 1...200)
func recentDurationNeverOverflowsAndStaysInRange(seed: UInt64) {
    var rng = generator(seed)
    let amount =
        Int.random(in: Int.min...Int.max, using: &rng) >> Int.random(in: 0...63, using: &rng)
    let unit = "mhds".randomElement(using: &rng) ?? "h"
    let text = "\(amount)\(unit)"
    let hours = amount.multipliedReportingOverflow(by: 60)
    let minutes: Int? =
        switch unit {
        case "m": amount
        case "h": hours.overflow ? nil : hours.partialValue
        default: nil
        }
    let expected = minutes.flatMap { (1...RecentDuration.maximumMinutes).contains($0) ? $0 : nil }

    #expect(RecentDuration.minutes(from: text) == expected, "\(text)")
}

@Test(arguments: 1...200)
func captureIntervalAcceptsOnlyRealNumbersFromTheMinimum(seed: UInt64) {
    var rng = generator(seed)
    let minimum = UserSettings.minimumCaptureInterval
    let candidates = [
        Double(bitPattern: rng.next()), Double.random(in: -2...2, using: &rng),
        Double.random(in: 0...1_000_000, using: &rng), .nan, -.nan, .infinity, -.infinity,
        minimum, minimum.nextDown, minimum.nextUp, .greatestFiniteMagnitude,
    ]
    let value = candidates.randomElement(using: &rng) ?? .nan
    let valid = value >= minimum && value < .infinity
    #expect(CaptureInterval.isValid(value) == valid, "\(value)")

    let settings = UserSettings(captureIntervalSeconds: value)
    if value.isFinite || value.isNaN {
        #expect(((try? settings.applied(to: RecallConfig())) != nil) == valid, "\(value)")
    }
}

@Test(arguments: 1...200)
func dataDirectoryTreatsABlankFlagAsNoFlag(seed: UInt64) {
    var rng = generator(seed)
    let spaces = Array(" \t\n\r\u{00A0}\u{2003}\u{3000}\u{2028}")
    func blank() -> String {
        String(
            (0..<Int.random(in: 0...4, using: &rng)).map { _ in
                spaces.randomElement(using: &rng) ?? " "
            }
        )
    }
    let name = "Recall\(rng.next())"
    let key = DataDirectory.environmentKey
    let environment =
        [[:], [key: blank()], [key: "/tmp/" + name], [key: "~/" + name]]
        .randomElement(using: &rng) ?? [:]
    let flag = blank()
    let home = FileManager.default.homeDirectoryForCurrentUser

    #expect(
        DataDirectory.resolve(flag: flag, environment: environment)
            == DataDirectory.resolve(flag: nil, environment: environment),
        "\(flag.debugDescription) \(environment)"
    )
    #expect(
        DataDirectory.resolve(flag: flag, environment: [key: blank()])
            == RecallConfig.defaultDataDirectory,
        "\(flag.debugDescription)"
    )
    #expect(
        DataDirectory.resolve(flag: "~/" + name, environment: environment).path
            == home.appendingPathComponent(name).path,
        "\(name) \(environment)"
    )
}
