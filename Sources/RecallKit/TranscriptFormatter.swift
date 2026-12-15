import Foundation
import RecallAudio
import RecallStorage

public enum TranscriptFormatter {
    public static func text(_ records: [TranscriptRecord], timeZone: TimeZone = .current)
        -> String
    {
        guard !records.isEmpty else { return "No transcript." }
        let records = SpeakerIntroductions.named(records)
        let formatter = dateFormatter(timeZone, format: SinceParser.displayFormat)
        return records.map { record in
            let time = formatter.string(from: record.startedAt)
            let speaker = TerminalText.clean(record.speaker ?? "Unknown speaker")
            let text = TerminalText.clean(record.text)
            return "\(time)  \(speaker) (\(record.stream.rawValue))  \(text)"
        }
        .joined(separator: "\n")
    }

    public static func fileText(_ records: [TranscriptRecord], fileStart: Date) -> String {
        guard !records.isEmpty else { return "No speech found." }
        return SpeakerIntroductions.named(records).map { record in
            let start = offset(record.startedAt.timeIntervalSince(fileStart))
            let end = offset(record.endedAt.timeIntervalSince(fileStart))
            let speaker = TerminalText.clean(record.speaker ?? "Unknown speaker")
            return "[\(start) - \(end)] \(speaker): \(TerminalText.clean(record.text))"
        }
        .joined(separator: "\n")
    }

    public static func text(_ hits: [TranscriptHit], timeZone: TimeZone = .current) -> String {
        guard !hits.isEmpty else { return "No matches." }
        let formatter = dateFormatter(timeZone, format: SinceParser.displayFormat)
        return hits.map { hit in
            let time = formatter.string(from: hit.record.startedAt)
            let speaker = TerminalText.clean(hit.record.speaker ?? "Unknown speaker")
            let snippet = TerminalText.clean(hit.snippet)
            return "\(time)  \(speaker) (\(hit.record.stream.rawValue))\n  \(snippet)"
        }
        .joined(separator: "\n\n")
    }

    public static func json(_ records: [TranscriptRecord]) throws -> String {
        try encode(SpeakerIntroductions.named(records).map { JSONRow(record: $0, snippet: nil) })
    }

    public static func json(_ hits: [TranscriptHit]) throws -> String {
        try encode(hits.map { JSONRow(record: $0.record, snippet: $0.snippet) })
    }

    static func offset(_ seconds: TimeInterval) -> String {
        let tenths = Int((max(0, seconds) * 10).rounded())
        let hours = tenths / 36_000
        let minutes = tenths / 600 % 60
        let wholeSeconds = tenths / 10 % 60
        return String(format: "%02d:%02d:%02d.%d", hours, minutes, wholeSeconds, tenths % 10)
    }

    private static func dateFormatter(_ timeZone: TimeZone, format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }

    private static func encode(_ rows: [JSONRow]) throws -> String {
        guard !rows.isEmpty else { return "[]" }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(rows), as: UTF8.self)
    }

    private struct JSONRow: Encodable {
        let start: Date
        let end: Date
        let stream: String
        let speaker: String?
        let text: String
        let snippet: String?

        init(record: TranscriptRecord, snippet: String?) {
            start = record.startedAt
            end = record.endedAt
            stream = record.stream.rawValue
            speaker = record.speaker
            text = record.text
            self.snippet = snippet
        }
    }
}
