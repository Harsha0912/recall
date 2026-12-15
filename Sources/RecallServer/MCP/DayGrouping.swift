import Foundation

enum DayGrouping {
    struct Day: Sendable, Equatable {
        var start: Date
        var lines: [String]
    }

    static func group(
        _ hits: [(date: Date, line: String)],
        timeZone: TimeZone,
        budget: Int? = nil,
        header: (Date) -> String
    ) -> [Day] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var days: [Day] = []
        var used = 0
        for hit in hits {
            let start = calendar.startOfDay(for: hit.date)
            let index = days.firstIndex { $0.start == start }
            var cost = hit.line.utf8.count + 1
            if index == nil { cost += header(start).utf8.count + 1 }
            if let budget, used > 0, used + cost > budget { break }
            used += cost
            if let index {
                days[index].lines.append(hit.line)
            } else {
                days.append(Day(start: start, lines: [hit.line]))
            }
        }
        return days
    }
}
