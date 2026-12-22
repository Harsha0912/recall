import Foundation
import RecallCore
import RecallStorage

public enum Diversify {
    public static let nearDistance = 3
    static let speechStartDifference: TimeInterval = 1
    static let fewestSpeechWords = 4

    public static func apply(_ items: [SearchItem]) -> [SearchItem] {
        var kept: [SearchItem] = []
        var screens: [Int: [Int]] = [:]
        for item in items {
            guard case .screen(let moment) = item.source,
                moment.text.contains(where: { $0.isLetter || $0.isNumber })
            else {
                kept.append(item)
                continue
            }
            let text = comparable(moment.text)
            let key = text.hashValue
            if let match = screens[key]?.first(where: { index in
                guard case .screen(let other) = kept[index].source, moment.url == other.url,
                    nearby(moment, other)
                else { return false }
                return moment.text == other.text || text == comparable(other.text)
            }) {
                kept[match].similar += 1
                kept[match].groupedScreenIDs.append(moment.id)
                continue
            }
            screens[key, default: []].append(kept.count)
            kept.append(item)
        }
        return kept
    }

    nonisolated(unsafe) static var movesRepeats = true

    static func repeatsLast(_ items: [SearchItem], query: String, limit: Int) -> [SearchItem] {
        guard movesRepeats else { return Array(items.prefix(limit)) }
        let words = query.lowercased().split { !$0.isLetter && !$0.isNumber }
            .filter { $0.count > 1 }.map(String.init)
        guard !words.isEmpty else { return Array(items.prefix(limit)) }
        var seen: Set<[String]> = []
        var first: [SearchItem] = []
        var repeats: [SearchItem] = []
        for item in items {
            guard first.count < limit else { break }
            guard case .screen(let moment) = item.source else {
                first.append(item)
                continue
            }
            let lines = moment.text.lowercased().split(whereSeparator: \.isNewline)
                .filter { line in words.contains { line.contains($0) } }
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard !lines.isEmpty else {
                first.append(item)
                continue
            }
            let evidence = [moment.appName, moment.windowTitle] + Set(lines).sorted()
            if seen.insert(evidence).inserted {
                first.append(item)
            } else {
                repeats.append(item)
            }
        }
        return Array((first + repeats).prefix(limit))
    }

    static func groupSpeech(_ items: [SearchItem]) -> [SearchItem] {
        var kept: [SearchItem] = []
        var speech: [String: [Int]] = [:]
        for item in items {
            guard case .audio(let record) = item.source else {
                kept.append(item)
                continue
            }
            let text = comparable(record.text)
            guard text.split(whereSeparator: \.isWhitespace).count >= fewestSpeechWords else {
                kept.append(item)
                continue
            }
            if let match = speech[text]?.first(where: { index in
                guard case .audio(let other) = kept[index].source else { return false }
                return savedTogether(record, other)
            }) {
                kept[match] = original(of: kept[match], item)
                continue
            }
            speech[text, default: []].append(kept.count)
            kept.append(item)
        }
        return kept
    }

    private static func original(of first: SearchItem, _ second: SearchItem) -> SearchItem {
        var shown = first
        if case .audio(let left) = first.source, case .audio(let right) = second.source,
            left.stream == .mic, right.stream == .system
        {
            shown.source = second.source
            shown.snippet = second.snippet
            shown.foundBy.formUnion(second.foundBy)
        }
        shown.similar += second.similar + 1
        return shown
    }

    private static func savedTogether(_ left: TranscriptRecord, _ right: TranscriptRecord) -> Bool {
        abs(left.startedAt.timeIntervalSince(right.startedAt)) <= speechStartDifference
            && left.startedAt < right.endedAt && right.startedAt < left.endedAt
    }

    private static func comparable(_ text: String) -> String {
        autoreleasepool {
            let words = text.lowercased().replacingOccurrences(
                of: #"(?<=\p{L})\.(?=\p{L})|(?<=[\p{L}\p{N}])[,.:;](?=\s|$)"#,
                with: " ",
                options: .regularExpression
            )
            return words.replacingOccurrences(
                of: #"\s{2,}|[^\S ]"#,
                with: " ",
                options: .regularExpression
            ).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private static func nearby(_ left: Moment, _ right: Moment) -> Bool {
        let (first, last) = left.timestamp <= right.timestamp ? (left, right) : (right, left)
        let end = max(first.timestamp, first.updatedAt ?? first.timestamp)
        return last.timestamp.timeIntervalSince(end) <= SessionSplitter.maximumGap
    }
}
