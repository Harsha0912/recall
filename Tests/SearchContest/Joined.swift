import Foundation
import RecallCore
import RecallKit

@testable import RecallServer
@testable import RecallStorage

struct JoinedMoment {
    var first: Date
    var last: Date
    var hits: [SearchResult]
}

struct Joined {
    let database: RecallDatabase
    let budget: Int
    let window: TimeInterval
    static let slack: TimeInterval = 2

    func reply(_ found: SearchReply, query: String) throws -> String {
        let moments = grouped(found.results)
        guard !moments.isEmpty else { return "No match." }
        let wanted = Self.words(query)
        var lines: [String] = []
        if let note = found.note { lines.append("Note: " + note) }
        var left = budget - lines.reduce(0) { $0 + $1.utf8.count + 1 }
        let count = min(moments.count, max(1, min(5, budget / 350)))
        for (index, moment) in moments.prefix(count).enumerated() {
            let share = index == count - 1 ? left : left * 2 / (count - index + 1)
            let part = try describe(moment, number: index + 1, wanted: wanted, query: query, bytes: share)
            let size = part.utf8.count + 1
            guard index == 0 || size <= left else { break }
            lines.append(part)
            left -= size
        }
        return lines.joined(separator: "\n")
    }

    static func label(_ hit: SearchResult) -> String {
        let source =
            hit.kind == .screen
            ? "seen \(hit.app ?? "") | \(hit.windowTitle ?? "")" : "heard \(hit.speaker ?? "someone")"
        return stamp(hit.startedAt) + " " + clipped(MCPTools.outgoing(source), 50)
    }

    func also(_ moments: ArraySlice<JoinedMoment>) -> String {
        "Also: " + moments.map { Self.label($0.hits[0]) }.joined(separator: "; ")
    }

    func times(_ found: SearchReply) -> String {
        let moments = grouped(found.results)
        guard let first = found.results.first else { return "No match." }
        let tail = moments.count > 1 ? also(moments.dropFirst().prefix(2)) : ""
        let note = found.note.map { "Note: " + $0 + "\n" } ?? ""
        let head = note + "1. " + Self.label(first) + ": "
        let room = max(80, budget - head.utf8.count - tail.utf8.count - 1)
        return head + Self.clipped(MCPTools.outgoingSnippet(first.snippet), room) + "\n" + tail
    }

    func both(_ found: SearchReply, query: String) throws -> String {
        let moments = grouped(found.results)
        guard let first = moments.first else { return "No match." }
        let count = max(1, min(3, budget / 500))
        let rest = moments.dropFirst(count).prefix(2)
        let tail = rest.isEmpty ? "" : "\n" + also(rest)
        var kept = found
        kept.results = moments.prefix(count).flatMap(\.hits)
        guard !first.hits.isEmpty else { return "No match." }
        return try Joined(database: database, budget: budget - tail.utf8.count, window: window)
            .reply(kept, query: query) + tail
    }

    func grouped(_ results: [SearchResult]) -> [JoinedMoment] {
        var moments: [JoinedMoment] = []
        for hit in results {
            let end = max(hit.endedAt ?? hit.startedAt, hit.startedAt)
            if let index = moments.firstIndex(where: {
                hit.startedAt <= $0.last.addingTimeInterval(window)
                    && end >= $0.first.addingTimeInterval(-window)
            }) {
                moments[index].first = min(moments[index].first, hit.startedAt)
                moments[index].last = max(moments[index].last, end)
                moments[index].hits.append(hit)
            } else {
                moments.append(JoinedMoment(first: hit.startedAt, last: end, hits: [hit]))
            }
        }
        return moments
    }

    func describe(
        _ moment: JoinedMoment,
        number: Int,
        wanted: Set<String>,
        query: String,
        bytes: Int
    ) throws -> String {
        let start = moment.first.addingTimeInterval(-window)
        let end = moment.last.addingTimeInterval(window)
        var lines = ["\(number). \(Self.stamp(moment.first)) to \(Self.stamp(moment.last))"]
        var left = bytes - lines[0].utf8.count - 1
        let speech = try database.transcripts.segments(
            from: start, to: end, limit: 60, withTextOnly: true
        )
        let screens = try database.moments.moments(from: start, to: end, limit: 12)
        let hits = Set(moment.hits.filter { $0.kind == .audio }.map(\.startedAt))
        let middle = moment.hits[0].startedAt
        let heard = speech.sorted { one, two in
            let a = (hits.contains(one.startedAt) ? 1 : 0, Self.words(one.text).intersection(wanted).count)
            let b = (hits.contains(two.startedAt) ? 1 : 0, Self.words(two.text).intersection(wanted).count)
            if a != b { return a > b }
            return abs(one.startedAt.timeIntervalSince(middle))
                < abs(two.startedAt.timeIntervalSince(middle))
        }
        var seen: [(at: Date, text: String)] = []
        for hit in moment.hits where hit.kind == .screen {
            let text = "seen in \(hit.app ?? "") | \(hit.windowTitle ?? ""): \(hit.snippet)"
            seen.append((hit.startedAt, text))
        }
        if seen.isEmpty, let screen = screens.last(where: {
            $0.timestamp <= middle
                && ($0.updatedAt ?? $0.timestamp).addingTimeInterval(Self.slack) >= middle
        }) {
            let body = AnswerLines.excerpt(of: screen.text, for: query) ?? Self.unusual(screen, screens)
            seen.append((screen.timestamp, "seen in \(screen.appName) | \(screen.windowTitle): \(body)"))
        }
        let half = left / 2
        var shown: Set<String> = []
        for item in seen {
            let room = heard.isEmpty ? left : left - half
            let text = "  " + Self.clipped(MCPTools.outgoingSnippet(item.text), max(60, min(room, 420)))
            guard shown.insert(text).inserted, text.utf8.count + 1 <= room else { continue }
            lines.append(text)
            left -= text.utf8.count + 1
        }
        var kept: [(at: Date, text: String)] = []
        for record in heard {
            let text = "  heard \(record.speaker ?? "someone"): \(MCPTools.outgoing(record.text))"
            let cut = Self.clipped(text, 300)
            guard cut.utf8.count + 1 <= left else { continue }
            kept.append((record.startedAt, cut))
            left -= cut.utf8.count + 1
        }
        lines += kept.sorted { $0.at < $1.at }.map(\.text)
        return lines.joined(separator: "\n")
    }

    static func unusual(_ screen: Moment, _ near: [Moment]) -> String {
        let lines = screen.text.split(whereSeparator: \.isNewline).map(String.init)
        return lines.sorted { $0.count > $1.count }.prefix(3).joined(separator: " / ")
    }

    static func words(_ text: String) -> Set<String> {
        Set(
            text.lowercased().split { !$0.isLetter && !$0.isNumber }
                .filter { $0.count > 3 }
                .map(String.init)
        )
    }

    static func clipped(_ text: String, _ bytes: Int) -> String {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard flat.utf8.count > bytes else { return flat }
        var kept = flat.prefix(bytes)
        while kept.utf8.count > bytes - 3 { kept.removeLast() }
        return kept + "…"
    }

    static func stamp(_ date: Date) -> String {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down)).ISO8601Format()
    }
}
