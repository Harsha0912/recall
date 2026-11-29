import Foundation

/// Turns what a person typed into a safe FTS5 query.
///
/// FTS5 has its own query language where `"`, `*`, `-`, `:`, `(`, `AND` and
/// `NEAR` mean something. If we passed raw text through, a search for
/// `C++ (draft)` would be a syntax error. Instead we pull out the words and
/// quote each one, so FTS5 only ever sees plain phrases joined by AND.
enum SearchQuery {
    /// Returns an FTS5 query, or nil when there is nothing to search for.
    ///
    /// A word that ends in `*` keeps it, so `meet*` finds "meeting".
    static func ftsQuery(from userText: String) -> String? {
        let terms = userText.split(whereSeparator: \.isWhitespace).compactMap(term)
        return terms.isEmpty ? nil : terms.joined(separator: " ")
    }

    /// Turns one typed word into one quoted FTS5 phrase.
    ///
    /// The index splits stored text at punctuation, so `github.com` is stored
    /// as the two tokens `github` and `com`. We split the typed word the same
    /// way and keep the pieces together as a phrase, `"github com"`, which
    /// finds them side by side. Dropping the dot instead would search for
    /// `githubcom`, which is not in the index.
    private static func term(from word: Substring) -> String? {
        let isPrefix = word.hasSuffix("*")
        let spaced = String(word.map { $0.isLetter || $0.isNumber ? $0 : " " })
        let pieces = spaced.split(separator: " ")
        guard !pieces.isEmpty else { return nil }
        let quoted = "\"\(pieces.joined(separator: " "))\""
        return isPrefix ? quoted + "*" : quoted
    }
}
