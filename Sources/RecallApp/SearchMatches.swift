import Foundation
import RecallKit
import RecallStorage

extension SearchRequest {
    var completesLastWord: Bool {
        let last = query.split(whereSeparator: \.isWhitespace).last
        return !phrase && (last?.count ?? 0) >= 2
            && query.last.map { $0.isLetter || $0.isNumber } == true
    }
}

struct SearchMatches: Equatable, Sendable {
    static let passage = 12

    private struct Term {
        let pieces: [String]
        let isPrefix: Bool

        func matches(_ words: [String], at index: Int) -> Bool {
            guard index + pieces.count <= words.count else { return false }
            for (offset, piece) in pieces.enumerated() {
                let word = words[index + offset]
                let open = isPrefix && offset == pieces.count - 1
                guard
                    open
                        ? word.unicodeScalars.starts(with: piece.unicodeScalars) : word == piece
                else { return false }
            }
            return true
        }
    }

    private struct Hit {
        let word: Int
        let term: Int
        let range: Range<String.Index>
    }

    private(set) var words: [Range<String.Index>] = []
    private(set) var stops: [Range<String.Index>] = []

    init() {}

    init(of request: SearchRequest, in text: String) {
        let terms = Self.terms(of: request)
        guard !terms.isEmpty else { return }
        let found = Self.words(in: text[...])
        let folded = found.map(Self.folded)
        var hits: [Hit] = []
        for index in found.indices {
            for (number, term) in terms.enumerated() where term.matches(folded, at: index) {
                let last = found[index + term.pieces.count - 1]
                let range = found[index].startIndex..<last.endIndex
                hits.append(Hit(word: index, term: number, range: range))
            }
        }
        words = Self.joined(hits.map(\.range))
        stops = Self.densest(hits)
    }

    mutating func follow(_ layout: CapturedText) {
        stops = layout.readingOrder(stops)
    }

    private static func terms(of request: SearchRequest) -> [Term] {
        if request.phrase {
            let pieces = words(in: request.query[...]).map(folded)
            return pieces.isEmpty ? [] : [Term(pieces: pieces, isPrefix: false)]
        }
        let all = request.query.split(whereSeparator: \.isWhitespace)
        let typed = SearchQuery.tellingWords(all)
        return typed.enumerated().compactMap { index, word in
            let pieces = words(in: word).map(folded)
            guard !pieces.isEmpty else { return nil }
            let completes = request.completesLastWord && index == all.count - 1
            return Term(pieces: pieces, isPrefix: completes || word.last == "*")
        }
    }

    private static func words(in text: Substring) -> [Substring] {
        text.unicodeScalars.split { !SearchQuery.isWordPart($0) }
            .filter { !$0.allSatisfy(\.properties.isGraphemeExtend) }
            .map(Substring.init)
    }

    private static func folded(_ word: Substring) -> String {
        word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static func joined(_ ranges: [Range<String.Index>]) -> [Range<String.Index>] {
        var joined: [Range<String.Index>] = []
        for range in ranges {
            if let last = joined.last, range.lowerBound < last.upperBound {
                joined[joined.count - 1] =
                    last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                joined.append(range)
            }
        }
        return joined
    }

    private static func densest(_ hits: [Hit]) -> [Range<String.Index>] {
        let counts = hits.indices.map { first in
            let near = hits[first...].prefix { $0.word < hits[first].word + passage }
            return Set(near.map(\.term)).count
        }
        guard let best = counts.max() else { return [] }
        var stops: [Range<String.Index>] = []
        var index = 0
        while index < hits.count {
            guard counts[index] == best else {
                index += 1
                continue
            }
            var start = index
            let reach = hits[index].word + passage
            if best > 1 {
                while start + 1 < hits.count, counts[start + 1] == best,
                    hits[start + 1].word < reach
                {
                    start += 1
                }
            }
            stops.append(hits[start].range)
            let end = hits[start].word + passage
            while index < hits.count, hits[index].word < end { index += 1 }
        }
        return stops
    }
}
