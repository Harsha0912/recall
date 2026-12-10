import Foundation

public struct Redactor: Sendable {
    public let rules: [RedactionRule]

    public init(rules: [RedactionRule] = RedactionRule.builtIn) {
        self.rules = rules
    }

    public func redact(_ text: String) -> String {
        var result = text
        for rule in rules {
            result = apply(rule, to: result)
        }
        return result
    }

    public func redactURL(_ url: String) -> String {
        let escaped = redact(url)
        let decoded = escaped.replacingOccurrences(of: "+", with: " ").removingPercentEncoding
        guard let decoded, decoded != escaped else { return escaped }
        let redactedDecoded = redact(decoded)
        return redactedDecoded == decoded ? escaped : redactedDecoded
    }

    private func apply(_ rule: RedactionRule, to text: String) -> String {
        let original = text as NSString
        let matches = rule.pattern.matches(
            in: text,
            range: NSRange(location: 0, length: original.length)
        )
        let output = NSMutableString(string: original)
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
