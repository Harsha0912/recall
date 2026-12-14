import Foundation
import RecallCore

enum MCPSearchLines {
    static func text(
        _ reply: SearchReply,
        preview: Bool,
        pagePort: Int = ServerSettings.defaultPort,
        timeZone: TimeZone = .current
    ) -> String {
        let day = RecallQueries.dayFormatter(timeZone)
        let clock = DayRecap.clockFormatter(timeZone)
        let hits = reply.results.enumerated().map { index, hit in
            let time = day.string(from: hit.startedAt) + " " + clock.string(from: hit.startedAt)
            let link = SearchPageLink.at(hit.startedAt, port: pagePort)
            return line(hit, number: index + 1, time: time, link: link)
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

    private static func line(_ hit: SearchResult, number: Int, time: String, link: String)
        -> String
    {
        let source = hit.app ?? hit.speaker ?? ""
        var head = "\(number). \(time) \(hit.kind.rawValue)"
        if !source.isEmpty { head += " " + DayRecap.oneLine(MCPTools.outgoing(source)) }
        if let title = hit.windowTitle, !RecallQueries.isUntitled(title) {
            head += " | " + DayRecap.oneLine(MCPTools.outgoing(title))
        }
        if let host = host(hit.url), !host.isEmpty { head += " (\(DayRecap.oneLine(host)))" }
        return head + " " + link + ": " + flat(hit.snippet)
    }

    private static func host(_ url: String?) -> String? {
        url.flatMap { URLComponents(string: $0)?.host }.map { MCPTools.outgoing($0) }
    }

    static func flat(_ text: String) -> String {
        var kept = String.UnicodeScalarView()
        for scalar in MCPTools.outgoing(text).unicodeScalars {
            kept.append(scalar.properties.generalCategory == .control ? " " : scalar)
        }
        return String(kept).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
