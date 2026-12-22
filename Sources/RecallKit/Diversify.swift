import Foundation
import RecallCore
import RecallStorage

public enum Diversify {
    public static let nearDistance = 3
    static let speechStartDifference: TimeInterval = 1
    static let fewestSpeechWords = 4
    static let sameLines = 0.7
    static let sameLinesByMeaning = 0.9

    public static func apply(_ items: [SearchItem]) -> [SearchItem] {
        var kept: [SearchItem] = []
        var screens: [UInt64: [Int]] = [:]
        var cleaned: [Int: String] = [:]
        for item in items {
            guard case .screen(let moment) = item.source,
                moment.text.contains(where: { $0.isLetter || $0.isNumber })
            else {
                kept.append(item)
                continue
            }
            let key = TextBytes.letterHash(of: moment.text)
            var text: String?
            if let match = screens[key]?.first(where: { index in
                guard case .screen(let other) = kept[index].source, moment.url == other.url,
                    nearby(moment, other)
                else { return false }
                if moment.text == other.text { return true }
                let mine = text ?? comparable(moment.text)
                let theirs = cleaned[index] ?? comparable(other.text)
                text = mine
                cleaned[index] = theirs
                return mine == theirs
            }) {
                kept[match].similar += 1
                kept[match].groupedScreenIDs.append(moment.id)
                continue
            }
            screens[key, default: []].append(kept.count)
            cleaned[kept.count] = text
            kept.append(item)
        }
        return kept
    }

    static func repeatsLast(
        _ items: [SearchItem],
        query: String,
        limit: Int,
        nearCopies: Bool = false,
        joiningSimilar: Bool = false
    ) -> [SearchItem] {
        let words = SearchQuery.tellingWords(
            query.lowercased().split { !$0.isLetter && !$0.isNumber }
                .filter { $0.count > 1 }.map(String.init)
        )
        guard !words.isEmpty else { return Array(items.prefix(limit)) }
        let folded = nearCopies ? words.map(fold) : []
        var windows: [[String]: Int] = [:]
        for case .screen(let moment) in items.map(\.source) {
            windows[[moment.appName, moment.windowTitle], default: 0] += 1
        }
        var seen: Set<[String]> = []
        var pages: [[String]: Shown] = [:]
        var copies: [SearchItem] = []
        var similar: [[String]: [Similar]] = [:]
        var older: [SearchItem] = []
        var first: [SearchItem] = []
        var repeats: [SearchItem] = []
        for item in items {
            guard first.count < limit else { break }
            guard case .screen(let moment) = item.source,
                windows[[moment.appName, moment.windowTitle], default: 0] > 1
            else {
                first.append(item)
                continue
            }
            let lines = TextBytes.lines(in: moment.text, containing: words)
            let window = [moment.appName, moment.windowTitle]
            if !lines.isEmpty, !seen.insert(window + lines.sorted()).inserted {
                repeats.append(item)
                continue
            }
            var matching: Set<String> = []
            if nearCopies, item.foundBy.contains(.keyword) {
                matching =
                    words == folded && TextBytes.hasNothingToFold(moment.text)
                    ? lines : TextBytes.lines(in: fold(moment.text), containing: folded)
            }
            guard !matching.isEmpty else {
                guard joiningSimilar, !item.foundBy.contains(.keyword) else {
                    first.append(item)
                    continue
                }
                let page = TextBytes.lineHashes(in: moment.text)
                let shown = similar[window] ?? []
                guard
                    let index = shown.firstIndex(where: {
                        nearlySame($0.page, page, lines: sameLinesByMeaning)
                    })
                else {
                    similar[window, default: []].append(
                        Similar(page: page, matching: lines, place: first.count)
                    )
                    first.append(item)
                    continue
                }
                let place = shown[index].place
                if shown[index].matching.isSubset(of: lines),
                    NewerFirst.lastSeen(item) > NewerFirst.lastSeen(first[place])
                {
                    older.append(first[place])
                    first[place] = item
                    similar[window]?[index].matching = lines
                } else {
                    older.append(item)
                }
                continue
            }
            let page = TextBytes.lineHashes(in: moment.text)
            let shown = pages[window] ?? Shown()
            if matching.isSubset(of: shown.matching),
                shown.pages.contains(where: { nearlySame($0, page, lines: sameLines) })
            {
                copies.append(item)
                continue
            }
            pages[window, default: Shown()].pages.append(page)
            pages[window, default: Shown()].matching.formUnion(matching)
            first.append(item)
        }
        let end = first.firstIndex { !$0.foundBy.contains(.keyword) } ?? first.endIndex
        first.insert(contentsOf: copies, at: end)
        return Array((first + older + repeats).prefix(limit))
    }

    private static func fold(_ text: String) -> String {
        TextBytes.ready(text) { $0.folding(options: .diacriticInsensitive, locale: nil) }
    }

    private struct Shown {
        var pages: [Set<UInt64>] = []
        var matching: Set<String> = []
    }

    private struct Similar {
        let page: Set<UInt64>
        var matching: Set<String>
        let place: Int
    }

    private static func nearlySame(
        _ first: Set<UInt64>,
        _ second: Set<UInt64>,
        lines sameLines: Double
    ) -> Bool {
        let (small, large) = first.count < second.count ? (first, second) : (second, first)
        guard !small.isEmpty, Double(small.count) >= sameLines * Double(large.count) else {
            return false
        }
        let shared = small.count(where: large.contains)
        return Double(shared) >= sameLines * Double(first.count + second.count - shared)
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
