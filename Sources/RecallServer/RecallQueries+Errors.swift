import Foundation
import RecallCore
import RecallStorage

extension RecallQueries {
    static let errorLimit = 5
    static let errorLineLength = 120

    public func recentErrors(_ parameters: QueryParameters) throws -> String {
        try parameters.requireOnly(["since", "until", "limit"])
        let range = try parameters.timeRange(defaultSpan: 7_200)
        let limit = try parameters.limit(default: Self.errorLimit, max: 20)
        let moments = try database.moments.moments(
            from: range.since,
            to: range.until,
            newestFirst: true
        )
        return Self.errorNote(moments, limit: limit, timeZone: .current)
    }

    static func errorNote(_ moments: [Moment], limit: Int, timeZone: TimeZone) -> String {
        let clock = DayRecap.clockFormatter(timeZone)
        var seen: Set<String> = []
        var lines: [String] = []
        for moment in moments where lines.count < limit {
            let errors = ErrorLineDetector.errors(in: moment.text, title: moment.windowTitle)
            for error in errors {
                guard lines.count < limit, seen.insert(error).inserted else { continue }
                let shown = DayRecap.oneLine(String(error.prefix(errorLineLength)))
                lines.append(
                    "\(clock.string(from: moment.timestamp)) \(DayRecap.oneLine(moment.appName)): "
                        + shown
                )
            }
        }
        guard !lines.isEmpty else { return "No error lines were on screen in that time." }
        let header =
            "Error lines seen on screen, newest first, times in \(timeZone.identifier):"
        return ([header] + lines).joined(separator: "\n")
    }
}
