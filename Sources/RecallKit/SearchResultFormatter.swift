import Foundation
import RecallStorage

public enum SearchResultFormatter {
    public static func text(_ hits: [SearchHit], timeZone: TimeZone = .current) -> String {
        guard !hits.isEmpty else { return "No matches." }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = SinceParser.displayFormat

        let blocks = hits.map { hit in
            let moment = hit.moment
            let time = formatter.string(from: moment.timestamp)
            let app = TerminalText.clean(moment.appName)
            let title = TerminalText.clean(moment.windowTitle)
            var lines = ["\(time)  \(app)  |  \(title)"]
            if let url = moment.url {
                lines.append("  \(TerminalText.clean(url))")
            }
            lines.append("  \(TerminalText.clean(oneLine(hit.snippet)))")
            return lines.joined(separator: "\n")
        }
        return blocks.joined(separator: "\n\n")
    }

    public static func json(_ hits: [SearchHit]) throws -> String {
        guard !hits.isEmpty else { return "[]" }
        let rows = hits.map { hit in
            JSONRow(
                id: hit.moment.id.uuidString,
                timestamp: hit.moment.timestamp,
                app: hit.moment.appName,
                bundleID: hit.moment.bundleID,
                windowTitle: hit.moment.windowTitle,
                url: hit.moment.url,
                snippet: hit.snippet
            )
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(rows), as: UTF8.self)
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    private struct JSONRow: Encodable {
        let id: String
        let timestamp: Date
        let app: String
        let bundleID: String
        let windowTitle: String
        let url: String?
        let snippet: String
    }
}
