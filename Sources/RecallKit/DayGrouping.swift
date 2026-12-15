import Foundation

public enum DayGrouping {
    public static let budget = 1_536

    public struct Day: Sendable, Equatable {
        public var start: Date
        public var lines: [String]
    }

    public struct Grouped: Sendable, Equatable {
        public var days: [Day]
        public var shown: Int
    }

    public static func group(
        _ hits: [(date: Date, line: String)],
        timeZone: TimeZone,
        budget: Int? = nil,
        header: (Date) -> String
    ) -> Grouped {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var days: [Day] = []
        var used = 0
        var shown = 0
        for hit in hits {
            let start = calendar.startOfDay(for: hit.date)
            let index = days.firstIndex { $0.start == start }
            var cost = hit.line.utf8.count + 1
            if index == nil { cost += header(start).utf8.count + 1 }
            if let budget, shown > 0, used + cost > budget { break }
            used += cost
            shown += 1
            if let index {
                days[index].lines.append(hit.line)
            } else {
                days.append(Day(start: start, lines: [hit.line]))
            }
        }
        return Grouped(days: days, shown: shown)
    }
}
