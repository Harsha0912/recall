import Foundation
import RecallStorage

public enum SearchItemFormatter {
    public static func text(_ response: SearchResponse, timeZone: TimeZone = .current) -> String {
        var blocks: [String] = []
        if let note = response.note {
            blocks.append(note)
        }
        guard !response.items.isEmpty else {
            return (blocks + ["No matches."]).joined(separator: "\n")
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = SinceParser.displayFormat
        for item in response.items {
            let time = formatter.string(from: item.time)
            var lines: [String]
            switch item.source {
            case .screen(let moment):
                let app = TerminalText.clean(moment.appName)
                let title = TerminalText.clean(moment.windowTitle)
                lines = ["\(time)  screen  \(app)  |  \(title)"]
                if let url = moment.url {
                    lines.append("  \(TerminalText.clean(url))")
                }
            case .audio(let record):
                let speaker = TerminalText.clean(record.speaker ?? "unknown speaker")
                lines = ["\(time)  audio   \(speaker) (\(record.stream.rawValue))"]
            }
            lines.append("  \(TerminalText.clean(oneLine(item.snippet)))")
            if item.similar > 0 {
                let noun = item.similar == 1 ? "match" : "matches"
                lines.append("  + \(item.similar) similar screen \(noun)")
            }
            blocks.append(lines.joined(separator: "\n"))
        }
        return blocks.joined(separator: "\n\n")
    }

    public static func json(_ response: SearchResponse) throws -> String {
        guard !response.items.isEmpty else { return "[]" }
        let rows = response.items.map(JSONRow.init)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(rows), as: UTF8.self)
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    private struct JSONRow: Encodable {
        let kind: String
        let time: Date
        let snippet: String
        let similar: Int
        let score: Double
        let foundBy: [String]
        var id: String
        var app: String?
        var bundleID: String?
        var windowTitle: String?
        var url: String?
        var speaker: String?
        var stream: String?
        var endedAt: Date?

        init(_ item: SearchItem) {
            time = item.time
            snippet = item.snippet
            similar = item.similar
            score = item.score
            foundBy = item.foundBy.map(\.rawValue).sorted()
            switch item.source {
            case .screen(let moment):
                kind = "screen"
                id = moment.id.uuidString
                app = moment.appName
                bundleID = moment.bundleID
                windowTitle = moment.windowTitle
                url = moment.url
            case .audio(let record):
                kind = "audio"
                id = String(record.id ?? 0)
                speaker = record.speaker
                stream = record.stream.rawValue
                endedAt = record.endedAt
            }
        }
    }
}
