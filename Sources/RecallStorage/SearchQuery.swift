import Foundation

enum SearchQuery {
    static func ftsQuery(from userText: String) -> String? {
        let terms = userText.split(whereSeparator: \.isWhitespace).compactMap(term)
        return terms.isEmpty ? nil : terms.joined(separator: " ")
    }

    private static func term(from word: Substring) -> String? {
        let isPrefix = word.unicodeScalars.last == "*"
        let pieces = word.unicodeScalars.split { !isWordPart($0) }.map(String.init)
        guard !pieces.isEmpty else { return nil }
        let quoted = "\"\(pieces.joined(separator: " "))\""
        return isPrefix ? quoted + "*" : quoted
    }

    private static func isWordPart(_ scalar: Unicode.Scalar) -> Bool {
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
