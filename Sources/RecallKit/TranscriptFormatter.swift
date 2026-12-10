import Foundation
import RecallStorage

/// Turns transcript rows into the text `recall transcript` and
/// `recall transcribe` print. It lives here so tests can check the output.
public enum TranscriptFormatter {
    /// One line per segment: time, speaker and stream, then the words.
    ///
    ///     2026-11-28 14:03:12  Speaker 1 (system)  Shall we start?
    public static func text(_ records: [TranscriptRecord], timeZone: TimeZone = .current)
        -> String
    {
        guard !records.isEmpty else { return "No transcript." }
        let formatter = dateFormatter(timeZone, format: "yyyy-MM-dd HH:mm:ss")
        return records.map { record in
            let time = formatter.string(from: record.startedAt)
            let speaker = record.speaker ?? "Unknown speaker"
            return "\(time)  \(speaker) (\(record.stream.rawValue))  \(record.text)"
        }
        .joined(separator: "\n")
    }

    /// For a file: times from the start of the file instead of clock times.
    ///
    ///     [00:01:02.5 - 00:01:04.0] Speaker 2: Shall we start?
    public static func fileText(_ records: [TranscriptRecord], fileStart: Date) -> String {
        guard !records.isEmpty else { return "No speech found." }
        return records.map { record in
            let start = offset(record.startedAt.timeIntervalSince(fileStart))
            let end = offset(record.endedAt.timeIntervalSince(fileStart))
            let speaker = record.speaker ?? "Unknown speaker"
            return "[\(start) - \(end)] \(speaker): \(record.text)"
        }
        .joined(separator: "\n")
    }

    /// Search results: time and speaker, then the snippet with `**` around
    /// the matching words.
    public static func text(_ hits: [TranscriptHit], timeZone: TimeZone = .current) -> String {
        guard !hits.isEmpty else { return "No matches." }
        let formatter = dateFormatter(timeZone, format: "yyyy-MM-dd HH:mm:ss")
        return hits.map { hit in
            let time = formatter.string(from: hit.record.startedAt)
            let speaker = hit.record.speaker ?? "Unknown speaker"
            return "\(time)  \(speaker) (\(hit.record.stream.rawValue))\n  \(hit.snippet)"
        }
        .joined(separator: "\n\n")
    }

    /// A JSON array for scripts. Times are ISO 8601 in UTC. Nothing prints `[]`.
    public static func json(_ records: [TranscriptRecord]) throws -> String {
        try encode(records.map { JSONRow(record: $0, snippet: nil) })
    }

    /// Search results as JSON, with the snippet next to the full text.
    public static func json(_ hits: [TranscriptHit]) throws -> String {
        try encode(hits.map { JSONRow(record: $0.record, snippet: $0.snippet) })
    }

    /// `62.5` becomes `00:01:02.5`.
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
