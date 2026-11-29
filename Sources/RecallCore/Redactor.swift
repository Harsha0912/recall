import Foundation

/// Masks secrets in captured text before it reaches the database.
///
/// Card numbers, API keys, private keys and passwords should never be saved,
/// even encrypted. Redacting before storage means a leaked database or a bad
/// search result cannot expose them.
///
/// Rules run in order. Earlier rules cover bigger things, such as a whole
/// private key, so later rules do not mask pieces of it first.
public struct Redactor: Sendable {
    public let rules: [RedactionRule]

    public init(rules: [RedactionRule] = RedactionRule.builtIn) {
        self.rules = rules
    }

    /// Returns `text` with every secret replaced by a mask such as `[REDACTED:card]`.
    ///
    /// Running it twice gives the same result as running it once, because no
    /// rule matches a mask.
    public func redact(_ text: String) -> String {
        var result = text
        for rule in rules {
            result = apply(rule, to: result)
        }
        return result
    }

    private func apply(_ rule: RedactionRule, to text: String) -> String {
        let original = text as NSString
        let matches = rule.pattern.matches(
            in: text,
            range: NSRange(location: 0, length: original.length)
        )
        let output = NSMutableString(string: original)
        // Replace from the end backwards so earlier ranges stay valid.
        for match in matches.reversed() {
            let range = match.range(at: rule.secretGroup)
            guard range.location != NSNotFound else { continue }
            let candidate = original.substring(with: range)
            for part in rule.secretParts(candidate).reversed() {
                let inCandidate = NSRange(part, in: candidate)
                let inText = NSRange(
                    location: range.location + inCandidate.location,
                    length: inCandidate.length
                )
                output.replaceCharacters(in: inText, with: rule.mask)
            }
        }
        return output as String
    }
}
