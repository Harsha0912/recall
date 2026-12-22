import Foundation

package enum SearchQuery {
    static func ftsQuery(from userText: String, phrase: Bool = false) -> String? {
        if phrase {
            return quoted(userText[...]).map { "text : " + $0 }
        }
        let terms = userText.split(whereSeparator: \.isWhitespace).compactMap(term)
        return terms.isEmpty ? nil : terms.joined(separator: " ")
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
