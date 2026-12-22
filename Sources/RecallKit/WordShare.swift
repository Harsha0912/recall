import Foundation
import RecallCore
import RecallStorage

struct WordShare {
    static let bonus: Float = 0.3
    static let fewestWords = 2
    private static let maximumTerms = 12

    private struct Term: Equatable {
        var pieces: [[UInt8]]
        var isPrefix: Bool
    }

    private let terms: [Term]
    private let initials: [Bool]
    private let hasPhrases: Bool

    init(_ query: String) {
        var terms: [Term] = []
        for word in Self.fold(query).split(whereSeparator: \.isWhitespace) {
            let pieces = Self.words(in: String(word)).map(String.init)
            guard let first = pieces.first else { continue }
            var term = Term(pieces: pieces.map { Array($0.utf8) }, isPrefix: false)
            if pieces.count == 1 {
                guard !Self.fillers.contains(first) else { continue }
                let stem = Self.stem(of: first)
                if first.allSatisfy(\.isLetter), stem.count >= 4 {
                    term = Term(pieces: [Array(stem.utf8)], isPrefix: true)
                }
            }
            if !terms.contains(term) { terms.append(term) }
        }
        self.terms = Array(terms.prefix(Self.maximumTerms))
        initials = TextBytes.initials(of: self.terms.compactMap(\.pieces.last))
        hasPhrases = self.terms.contains { $0.pieces.count > 1 }
    }

    func bonus(for source: SearchItem.Source) -> Float {
        guard !terms.isEmpty else { return 0 }
        let found =
            switch source {
            case .screen(let moment):
                mostTerms(
                    in: moment.text,
                    beside: mostTerms(
                        in: [moment.windowTitle, moment.appName, moment.url ?? ""]
                            .joined(separator: " "),
                        byLine: false
                    ),
                    byLine: true
                )
            case .audio(let record): mostTerms(in: record.text, byLine: false)
            }
        guard found.nonzeroBitCount >= min(Self.fewestWords, terms.count) else { return 0 }
        let share = Float(found.nonzeroBitCount) / Float(terms.count)
        return Self.bonus * share * share * share
    }

    private func mostTerms(in text: String, beside heading: UInt16 = 0, byLine: Bool) -> UInt16 {
        var text = TextBytes.ready(text, folding: Self.fold)
        return text.withUTF8 { bytes in
            var most = heading
            var previous: UInt16 = 0
            var line: UInt16 = 0
            var words: [Range<Int>] = []
            var start = -1
            var isBlank = true
            var index = 0
            while index <= bytes.count {
                let isEnd = index == bytes.count
                let (kind, width) = isEnd ? (.newline, 1) : TextBytes.kind(of: bytes, at: index)
                if kind == .word {
                    if start < 0 { start = index }
                    index += width
                    continue
                }
                if start >= 0 {
                    line |= terms(in: bytes, endingWith: start..<index, after: words)
                    if hasPhrases { words.append(start..<index) }
                    start = -1
                    isBlank = false
                } else if kind == .symbol {
                    isBlank = false
                }
                if kind == .newline, byLine || isEnd, !isBlank {
                    let together = heading | previous | line
                    if together.nonzeroBitCount > most.nonzeroBitCount { most = together }
                    previous = line
                    line = 0
                    words.removeAll(keepingCapacity: true)
                    isBlank = true
                }
                index += width
            }
            return most
        }
    }

    private func terms(
        in bytes: UnsafeBufferPointer<UInt8>,
        endingWith word: Range<Int>,
        after words: [Range<Int>]
    ) -> UInt16 {
        guard initials[Int(TextBytes.lowercase(bytes[word.lowerBound]))] else { return 0 }
        var found: UInt16 = 0
        for (index, term) in terms.enumerated() {
            guard let last = term.pieces.last,
                term.isPrefix ? word.count >= last.count : word.count == last.count,
                TextBytes.matches(last, in: bytes, at: word.lowerBound)
            else { continue }
            let earlier = term.pieces.dropLast()
            guard
                words.count >= earlier.count,
                zip(earlier, words.suffix(earlier.count)).allSatisfy({ piece, range in
                    range.count == piece.count
                        && TextBytes.matches(piece, in: bytes, at: range.lowerBound)
                })
            else { continue }
            found |= 1 << UInt16(index)
        }
        return found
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
