import Foundation
import RecallStorage

/// Turns search hits into the text `recall search` prints.
///
/// It lives here instead of in the CLI so tests can check the output
/// without running the command. Text output passes every captured field
/// through `TerminalText.clean`, so captured text cannot send escape codes
/// to the terminal. JSON output keeps the captured text as it is, for
/// scripts. The encoder escapes ESC and the other C0 controls, but not C1
/// controls such as U+009B or bidi marks, so JSON is not safe to print raw.
public enum SearchResultFormatter {
    /// One block per hit: time, app and window on the first line, then the
    /// URL if there is one, then the snippet.
    public static func text(_ hits: [SearchHit], timeZone: TimeZone = .current) -> String {
        guard !hits.isEmpty else { return "No matches." }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"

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

    /// A JSON array, for scripts and other tools. Times are ISO 8601 in UTC.
    /// No hits prints `[]`, so a script can always parse the output.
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

    /// Snippets can span several screen lines. Folding them into one keeps
    /// each hit easy to scan in a terminal.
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
