import Foundation
import RecallCore
import RecallStorage

struct WordShare {
    static let bonus: Float = 0.3
    static let nearbyLines = 2
    private static let maximumTerms = 12

    private struct Term: Equatable {
        var pieces: [String]
        var isPrefix: Bool
    }

    private let terms: [Term]

    init(_ query: String) {
        var terms: [Term] = []
        for word in Self.fold(query).split(whereSeparator: \.isWhitespace) {
            let pieces = Self.words(in: String(word)).map(String.init)
            guard let first = pieces.first else { continue }
            var term = Term(pieces: pieces, isPrefix: false)
            if pieces.count == 1 {
                guard !Self.fillers.contains(first) else { continue }
                let stem = Self.stem(of: first)
                if first.allSatisfy(\.isLetter), stem.count >= 4 {
                    term = Term(pieces: [stem], isPrefix: true)
                }
            }
            if !terms.contains(term) { terms.append(term) }
        }
        self.terms = Array(terms.prefix(Self.maximumTerms))
    }

    func bonus(for source: SearchItem.Source) -> Float {
        guard !terms.isEmpty else { return 0 }
        let found =
            switch source {
            case .screen(let moment):
                mostTerms(
                    in: moment.text,
                    beside: [moment.windowTitle, moment.appName, moment.url ?? ""]
                        .joined(separator: " ")
                )
            case .audio(let record): matches(in: record.text).nonzeroBitCount
            }
        let share = Float(found) / Float(terms.count)
        return Self.bonus * share * share * share
    }

    private func mostTerms(in text: String, beside heading: String) -> Int {
        let heading = matches(in: heading)
        var recent: [UInt16] = []
        var most = heading.nonzeroBitCount
        for line in text.split(whereSeparator: \.isNewline)
        where line.contains(where: { !$0.isWhitespace }) {
            recent = recent.suffix(Self.nearbyLines - 1) + [matches(in: String(line))]
            most = max(most, recent.reduce(heading, |).nonzeroBitCount)
        }
        return most
    }

    private func matches(in text: String) -> UInt16 {
        let words = Self.words(in: Self.fold(text))
        return terms.indices.reduce(into: 0) { found, index in
            if Self.contains(terms[index], in: words) { found |= 1 << UInt16(index) }
        }
    }

    private static func contains(_ term: Term, in words: [Substring]) -> Bool {
        let first = term.pieces[0]
        if term.isPrefix { return words.contains { $0.hasPrefix(first) } }
        return words.indices.contains { index in
            words[index] == first && words[index...].starts(with: term.pieces) { $0 == $1 }
        }
    }

    private static func words(in text: String) -> [Substring] {
        text.split { !$0.isLetter && !$0.isNumber }
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static func stem(of word: String) -> String {
        for suffix in ["ies", "ing", "ed", "es", "s"] where word.hasSuffix(suffix) {
            let stem = word.dropLast(suffix.count)
            if stem.count >= 4 { return String(stem) }
        }
        return word
    }

    private static let fillers: Set<String> = [
        "a", "an", "the", "of", "to", "in", "on", "at", "for", "from", "with", "by", "about", "as",
        "and", "or", "if", "so", "not", "no", "is", "are", "was", "were", "be", "been", "has",
        "have", "had", "do", "does", "did", "can", "could", "should", "would", "will", "what",
        "when", "where", "who", "whom", "which", "why", "how", "that", "this", "these", "those",
        "it", "its", "i", "me", "my", "we", "us", "our", "you", "your", "he", "she", "they", "them",
        "their",
    ]
}
