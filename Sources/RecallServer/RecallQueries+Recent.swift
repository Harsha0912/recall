import Foundation
import RecallStorage

extension RecallQueries {
    public func recentActivityNote(_ parameters: QueryParameters, pagePort: Int? = nil) throws
        -> String
    {
        let windows = try recentActivity(parameters).windows
        return Self.activityNote(windows, timeZone: .current, pagePort: pagePort)
    }

    static func activityNote(_ windows: [WindowVisit], timeZone: TimeZone, pagePort: Int? = nil)
        -> String
    {
        guard !windows.isEmpty else { return "No windows were recorded in that time." }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = timeZone
        day.dateFormat = "MM-dd HH:mm"
        let clock = DayRecap.clockFormatter(timeZone)
        let lines = windows.map { visit in
            let title = DayRecap.title(visit.windowTitle, app: visit.app)
            var line =
                "\(day.string(from: visit.firstSeen)) to \(clock.string(from: visit.lastSeen)) "
                + "\(DayRecap.oneLine(visit.app)): \(DayRecap.oneLine(title))"
            if let host = visit.url.flatMap({ URLComponents(string: $0)?.host }), !host.isEmpty {
                line += " (\(DayRecap.oneLine(host)))"
            }
            if let pagePort { line += " " + SearchPageLink.at(visit.firstSeen, port: pagePort) }
            return line
        }
        let header =
            "Windows, most recent first, first and last seen, times in \(timeZone.identifier), "
            + "no screen text:"
        return ([header] + lines).joined(separator: "\n")
    }
}
