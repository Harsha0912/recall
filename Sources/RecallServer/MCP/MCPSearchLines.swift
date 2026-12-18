import Foundation

enum MCPSearchLines {
    static func text(
        _ reply: SearchReply,
        preview: Bool,
        byDay: Bool = false,
        timeZone: TimeZone = .current
    ) -> String {
        if byDay { return dayText(reply, preview: preview, timeZone: timeZone) }
        let day = RecallQueries.dayFormatter(timeZone)
        let clock = DayRecap.clockFormatter(timeZone)
        let hits = reply.results.enumerated().map { index, hit in
            let time = day.string(from: hit.startedAt) + " " + clock.string(from: hit.startedAt)
            return line(hit, number: index + 1, time: time)
        }
        var kept = hits
        if preview {
            var used = 0
            let fits = hits.prefix { hit in
                used += hit.utf8.count + 1
                return used <= MCPSearchPreview.budget
            }
            kept = Array(fits.isEmpty ? hits.prefix(1) : fits)
        }
        let cut = kept.count < hits.count
        if hits.isEmpty { kept.append("No results.") }
        if let note = reply.note { kept.append("Note: " + flat(note)) }
        if cut { kept.append(MCPSearchPreview.hint) }
        return kept.joined(separator: "\n")
    }

    private static func dayText(
        _ reply: SearchReply,
        preview: Bool,
        timeZone: TimeZone
    ) -> String {
        let day = RecallQueries.dayFormatter(timeZone)
        let clock = DayRecap.clockFormatter(timeZone)
        let hits: [(date: Date, line: String)] = reply.results.enumerated().map { index, hit in
            let time = clock.string(from: hit.startedAt)
            return (date: hit.startedAt, line: line(hit, number: index + 1, time: time))
        }
        let budget = preview ? MCPSearchPreview.budget : nil
        let days = DayGrouping.group(hits, timeZone: timeZone, budget: budget) { start in
            day.string(from: start)
        }
        let shown = days.reduce(0) { $0 + $1.lines.count }
        var kept = days.flatMap { [day.string(from: $0.start)] + $0.lines }
        if hits.isEmpty { kept.append("No results.") }
        if let note = reply.note { kept.append("Note: " + flat(note)) }
        if shown < hits.count { kept.append(MCPSearchPreview.hint) }
        return kept.joined(separator: "\n")
    }

    private static func line(_ hit: SearchResult, number: Int, time: String) -> String {
        row(
            number: number,
            time: time,
            source: label(hit),
            snippet: flatSnippet(hit.snippet)
        )
    }

    private static func row(number: Int, time: String, source: String, snippet: String) -> String {
        "\(number). \(time) \(source): \(snippet)"
    }

    static func compact(_ reply: SearchReply, timeZone: TimeZone = .current) -> String {
        guard reply.results.count >= 5 else {
            return text(reply, preview: false, timeZone: timeZone)
        }
        let day = RecallQueries.dayFormatter(timeZone)
        let clock = DayRecap.clockFormatter(timeZone)
        var previousDay: String?
        var dateCount = 0
        var plain: [String] = []
        var labels: [Data: Int] = [:]
        var lines = ["Rank HHMM #source excerpt. Labels apply only to this reply."]
        for (index, hit) in reply.results.enumerated() {
            let date = day.string(from: hit.startedAt)
            if date != previousDay {
                lines.append(date)
                previousDay = date
                dateCount += 1
            }
            let source = label(hit)
            let key = Data(source.utf8)
            let id = labels[key] ?? (labels.count + 1)
            if labels[key] == nil {
                labels[key] = id
                lines.append("#\(id) \(source)")
            }
            let time = clock.string(from: hit.startedAt)
            let snippet = flatSnippet(hit.snippet)
            plain.append(
                row(number: index + 1, time: date + " " + time, source: source, snippet: snippet)
            )
            let hhmm = time.replacingOccurrences(of: ":", with: "")
            lines.append("\(index + 1) \(hhmm) #\(id) \(snippet)")
        }
        if let note = reply.note {
            let message = "Note: " + flat(note)
            lines.append(message)
            plain.append(message)
        }
        let original = plain.joined(separator: "\n")
        guard labels.count + dateCount < reply.results.count else { return original }
        let compact = lines.joined(separator: "\n")
        return compact.utf8.count < original.utf8.count ? compact : original
    }

    private static func label(_ hit: SearchResult) -> String {
        let source = hit.app ?? hit.speaker ?? ""
        var head = hit.kind.rawValue
        if !source.isEmpty { head += " " + DayRecap.oneLine(MCPTools.outgoing(source)) }
        if let title = hit.windowTitle, !RecallQueries.isUntitled(title) {
            head += " | " + DayRecap.oneLine(MCPTools.outgoing(title))
        }
        if let host = host(hit.url), !host.isEmpty { head += " (\(DayRecap.oneLine(host)))" }
        return head
    }

    private static func host(_ url: String?) -> String? {
        url.flatMap { URLComponents(string: $0)?.host }.map { MCPTools.outgoing($0) }
    }

    static func flat(_ text: String) -> String {
        oneLine(MCPTools.outgoing(text))
    }

    static func flatSnippet(_ text: String) -> String {
        oneLine(MCPTools.outgoingSnippet(text))
    }

    private static func oneLine(_ masked: String) -> String {
        var kept = String.UnicodeScalarView()
        for scalar in masked.unicodeScalars {
            kept.append(scalar.properties.generalCategory == .control ? " " : scalar)
        }
        return String(kept).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
