import Foundation

package enum SearchQuery {
    package static let mostWords = 64
    private static let wordsLookedAt = 256

    static func ftsQuery(from userText: String, phrase: Bool = false) -> String? {
        if phrase {
            return quoted(userText[...]).map { "text : " + $0 }
        }
        let terms = tellingWords(userText.split(whereSeparator: \.isWhitespace).compactMap(term))
        return terms.isEmpty ? nil : terms.joined(separator: " ")
    }

    package static func tellingWords<Word: Hashable & StringProtocol>(_ words: [Word]) -> [Word] {
        guard words.count > mostWords else { return words }
        var seen: Set<Word> = []
        var different: [Word] = []
        for word in words where seen.insert(word).inserted {
            different.append(word)
            if different.count == wordsLookedAt { break }
        }
        let lengths = different.map(\.utf8.count)
        return different.indices
            .sorted { (lengths[$1], $0) < (lengths[$0], $1) }
            .prefix(mostWords).sorted().map { different[$0] }
    }

    package static func looksUpLastWord(of userText: String) -> Bool {
        let terms = userText.split(whereSeparator: \.isWhitespace).compactMap(term)
        return terms.last.map(tellingWords(terms).contains) ?? false
    }

    private static func term(from word: Substring) -> String? {
        let isPrefix = word.unicodeScalars.last == "*"
        guard let quoted = quoted(word) else { return nil }
        return isPrefix ? quoted + "*" : quoted
    }

    private static func quoted(_ word: Substring) -> String? {
        let pieces = word.unicodeScalars.split { !isWordPart($0) }.map(String.init)
        guard !pieces.isEmpty else { return nil }
        return "\"\(pieces.joined(separator: " "))\""
    }

    package static func isWordPart(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
            .nonspacingMark, .spacingMark, .enclosingMark,
            .decimalNumber, .letterNumber, .otherNumber,
            .privateUse:
            return true
        default:
            return false
        }
    }
}
