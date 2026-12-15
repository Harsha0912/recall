import Foundation
import RecallStorage

extension RecallQueries {
    public func recentActivityNote(_ parameters: QueryParameters) throws -> String {
        Self.activityNote(try recentActivity(parameters).windows, timeZone: .current)
    }

    static func activityNote(_ windows: [WindowVisit], timeZone: TimeZone) -> String {
        guard !windows.isEmpty else { return "No windows were recorded in that time." }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = timeZone
        day.dateFormat = "MM-dd HH:mm"
        let clock = DayRecap.clockFormatter(timeZone)
        var lastShown: [TemporaryWindow: Date] = [:]
        let lines = windows.compactMap { visit -> String? in
            let title = DayRecap.title(visit.windowTitle, app: visit.app)
            let host = visit.url.flatMap { URLComponents(string: $0)?.host }
            if let key = TemporaryWindow(visit: visit, title: title, host: host) {
                if let seen = lastShown[key], seen.timeIntervalSince(visit.lastSeen) <= 180 {
                    return nil
                }
                lastShown[key] = visit.lastSeen
            }
            var line =
                "\(day.string(from: visit.firstSeen)) to \(clock.string(from: visit.lastSeen)) "
                + "\(DayRecap.oneLine(visit.app)): \(DayRecap.oneLine(title))"
            if let host, !host.isEmpty {
                line += " (\(DayRecap.oneLine(host)))"
            }
            return line
        }
        let header =
            "Windows, most recent first, first and last seen, times in \(timeZone.identifier), "
            + "no screen text:"
        return ([header] + lines).joined(separator: "\n")
    }
}

private struct TemporaryWindow: Hashable {
    let app: String
    let site: String?
    let title: String

    private static let ignored = CharacterSet.whitespacesAndNewlines.union(
        CharacterSet(charactersIn: ".…")
    )

    init?(visit: WindowVisit, title: String, host: String?) {
        let name = title.trimmingCharacters(in: Self.ignored).lowercased()
        guard name == "loading" || name == "sign in" else { return nil }
        guard title == visit.windowTitle || visit.windowTitle.hasSuffix(" - \(visit.app)") else {
            return nil
        }
        app = visit.app
        site = host?.lowercased() ?? visit.url
        self.title = name
    }
}
