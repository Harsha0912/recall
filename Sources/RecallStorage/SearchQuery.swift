import Foundation

enum SearchQuery {
    static func ftsQuery(from userText: String) -> String? {
        let terms = userText.split(whereSeparator: \.isWhitespace).compactMap(term)
        return terms.isEmpty ? nil : terms.joined(separator: " ")
    }

    private static func term(from word: Substring) -> String? {
        let isPrefix = word.hasSuffix("*")
        let spaced = String(word.map { $0.isLetter || $0.isNumber ? $0 : " " })
        let pieces = spaced.split(separator: " ")
        guard !pieces.isEmpty else { return nil }
        let quoted = "\"\(pieces.joined(separator: " "))\""
        return isPrefix ? quoted + "*" : quoted
    }
}
