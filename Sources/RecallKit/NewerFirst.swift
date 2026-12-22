import Foundation
import RecallStorage

package struct NewerFirst {
    package static let forPeople = 0.6
    package static let forApps = 0.15
    static let tinyLineShare = 0.5
    private static let halfAfterDays = 0.5
    private static let fewMatches = 5.0
    private static let manyMatches = 100.0
    private static let fewestOtherWords = 3
    private static let scriptsWithoutSpaces: [ClosedRange<UInt32>] = [
        0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF, 0x3040...0x30FF,
    ]

    private let words: Set<String>
    private let pull: Double
    private let now: Date
    private let best: Double
    private let namesOneThing: Bool
    private let keepsTiedPagesFirst: Bool

    init(query: String, matches: Int, strength: Double, now: Date, lists: Int = 2) {
        best = Double(lists) / (RankFusion.k + 1)
        words = Set(Self.words(in: query))
        self.now = now
        let content = max(1, words.count { !WordShare.fillers.contains($0) })
        let crowd =
            log(max(Double(matches), 1) / Self.fewMatches)
            / log(Self.manyMatches / Self.fewMatches)
        namesOneThing = strength > 0 && words.count == 1
        pull = strength * min(1, max(0, crowd)) / Double(content * content)
        keepsTiedPagesFirst = pull > 0 && content > 1
    }

    func ordered(_ matches: [SearchItem]) -> [SearchItem] {
        let sorted = matches.map { ($0, score($0, matching: $0.score)) }
            .enumerated()
            .sorted { ($1.element.1, $0.offset) < ($0.element.1, $1.offset) }
            .map { (offset: $0.offset, item: $0.element.0) }
        guard keepsTiedPagesFirst else { return sorted.map(\.item) }
        let pages = sorted.filter { $0.item.score > 0 && Self.isPage($0.item) }
        let tied = Dictionary(grouping: pages, by: \.item.score)
        var waiting = pages.sorted { $0.item.score > $1.item.score }[...]
        var placed: Set<Int> = []
        var result: [SearchItem] = []
        for match in sorted {
            while let page = waiting.first, placed.contains(page.offset) { waiting.removeFirst() }
            if !Self.isPage(match.item), let best = waiting.first?.item.score,
                best <= match.item.score
            {
                for page in tied[match.item.score] ?? []
                where page.offset < match.offset && placed.insert(page.offset).inserted {
                    result.append(page.item)
                }
            }
            if placed.insert(match.offset).inserted { result.append(match.item) }
        }
        return result
    }

    private static func isPage(_ item: SearchItem) -> Bool {
        if case .screen = item.source { return true }
        return false
    }

    func score(_ item: SearchItem, matching score: Double) -> Double {
        let days = max(0, now.timeIntervalSince(Self.lastSeen(item))) / 86_400
        let total = score / best + pull / (1 + days / Self.halfAfterDays)
        return saysLittleElse(item) ? total * Self.tinyLineShare : total
    }

    private func saysLittleElse(_ item: SearchItem) -> Bool {
        guard namesOneThing, case .audio(let record) = item.source,
            record.text.utf8.count <= 400, !Self.hasNoSpaces(record.text)
        else { return false }
        let others = Self.words(in: record.text).count { word in
            !words.contains { word.hasPrefix($0) }
        }
        return others < Self.fewestOtherWords
    }

    private static func hasNoSpaces(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            scalar.properties.isIdeographic
                || scriptsWithoutSpaces.contains { $0.contains(scalar.value) }
        }
    }

    private static func lastSeen(_ item: SearchItem) -> Date {
        switch item.source {
        case .screen(let moment): max(moment.timestamp, moment.updatedAt ?? moment.timestamp)
        case .audio(let record): record.startedAt
        }
    }

    private static func words(in text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }
}
