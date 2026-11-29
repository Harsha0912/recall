import Foundation

/// Turns what a person typed into a safe FTS5 query.
///
/// FTS5 has its own query language where `"`, `*`, `-`, `:`, `(`, `AND` and
/// `NEAR` mean something. If we passed raw text through, a search for
/// `C++ (draft)` would be a syntax error. Instead we pull out the words and
/// quote each one, so FTS5 only ever sees plain words joined by AND.
enum SearchQuery {
    /// Returns an FTS5 query, or nil when there is nothing to search for.
    ///
    /// A word that ends in `*` keeps it, so `meet*` finds "meeting".
    static func ftsQuery(from userText: String) -> String? {
        let terms = userText.split(whereSeparator: \.isWhitespace).compactMap(term)
        return terms.isEmpty ? nil : terms.joined(separator: " ")
    }

    private static func term(from word: Substring) -> String? {
        let isPrefix = word.hasSuffix("*")
        let cleaned = word.filter { $0.isLetter || $0.isNumber || $0 == "_" }
        guard !cleaned.isEmpty else { return nil }
        let quoted = "\"\(cleaned)\""
        return isPrefix ? quoted + "*" : quoted
    }
}
