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
    private let unfinished: String?
    private let wholeWordsFirst: Bool

    init(
        query: String,
        matches: Int,
        strength: Double,
        now: Date,
        lists: Int = 2,
        lastWordUnfinished: Bool = false,
        wholeWordsFirst: Bool = false
    ) {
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
        self.wholeWordsFirst = wholeWordsFirst
        unfinished =
            lastWordUnfinished && (pull > 0 || wholeWordsFirst) ? Self.lastWord(of: query) : nil
    }

    func ordered(_ matches: [SearchItem]) -> [SearchItem] {
        let whole = unfinished.map { word in matches.map { Self.has(word, in: $0.source) } }
        let someWhole = whole?.contains(true) == true
        let totals = matches.indices.map { index in
            score(
                matches[index],
                matching: matches[index].score,
                pulled: !someWhole || whole?[index] == true
            )
        }
        let isBefore = { (left: Int, right: Int) in
            (totals[right], left) < (totals[left], right)
        }
        let order = matches.indices.sorted(by: isBefore)
        let arranged = { (indices: [Int]) in
            guard wholeWordsFirst, someWhole, let whole else { return indices.map { matches[$0] } }
            return (indices.filter { whole[$0] } + indices.filter { !whole[$0] })
                .map { matches[$0] }
        }
        guard keepsTiedPagesFirst else { return arranged(order) }
        var waiting = matches.indices
        var placed: Set<Int> = []
        var result: [Int] = []
        for index in order {
            var tied: [Int] = []
            while let next = waiting.first {
                if !placed.contains(next) {
                    guard next < index, Self.isTied(matches[next], with: matches[index]) else {
                        break
                    }
                    tied.append(next)
                }
                waiting.removeFirst()
            }
            for place in tied.sorted(by: isBefore) + [index]
            where placed.insert(place).inserted {
                result.append(place)
            }
        }
        return arranged(result)
    }

    private static func isTied(_ page: SearchItem, with line: SearchItem) -> Bool {
        guard case .screen = page.source, case .audio = line.source else { return false }
        return page.score > 0 && page.score == line.score
    }

    static func lastWord(of query: String) -> String? { words(in: query).last }

    static func has(_ word: String, in source: SearchItem.Source) -> Bool {
        let texts =
            switch source {
            case .screen(let moment):
                [moment.windowTitle, moment.appName, moment.url ?? "", moment.text]
            case .audio(let record): [record.text, record.speaker ?? ""]
            }
        return texts.contains { TextBytes.hasWord(word, in: $0) }
    }

    func score(_ item: SearchItem, matching score: Double, pulled: Bool = true) -> Double {
        let days = max(0, now.timeIntervalSince(Self.lastSeen(item))) / 86_400
        let total = score / best + (pulled ? pull / (1 + days / Self.halfAfterDays) : 0)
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

    static func lastSeen(_ item: SearchItem) -> Date {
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
