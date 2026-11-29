import Foundation

/// One kind of secret the `Redactor` knows how to find and mask.
///
/// A rule is a regular expression plus an optional check. The regex finds
/// candidates, and the check throws out false alarms, such as a long number
/// that fails the card checksum. Keeping each rule small and named means you
/// can add a new one without reading the others.
///
/// Every repeat in a rule's regex needs an upper bound or a fixed anchor in
/// front of it. `[a-z]*key` with no bound tries every start position and
/// scans to the end of the run from each one, which takes a minute on 50,000
/// characters. `RedactorPerformanceTests` checks this for every rule.
public struct RedactionRule: Sendable {
    /// A short name for tests and docs, such as "GitHub token".
    public let name: String

    /// Goes into the mask, so `"card"` becomes `[REDACTED:card]`.
    public let label: String

    /// Finds candidate secrets in the text.
    public let pattern: NSRegularExpression

    /// Which capture group holds the secret. 0 means the whole match.
    ///
    /// Some rules match a little context so they only fire in the right place,
    /// such as `password=` before a password. Only the secret itself is masked,
    /// so the reader can still see what was there.
    public let secretGroup: Int

    /// Returns the parts of a candidate to mask, as ranges inside it.
    ///
    /// Most rules mask the whole candidate or nothing. Card numbers need more:
    /// the regex finds a run of digit groups, and only the groups that pass
    /// the Luhn check are masked.
    public let secretParts: @Sendable (String) -> [Range<String.Index>]

    /// The text that replaces a secret.
    public var mask: String { "[REDACTED:\(label)]" }

    /// Makes a rule that masks a whole candidate when `isSecret` says yes.
    ///
    /// `regex` must be a valid pattern. A typo here is a bug in our code, so
    /// the program stops loudly instead of silently skipping the rule.
    public init(
        name: String,
        label: String,
        regex: String,
        caseInsensitive: Bool = false,
        secretGroup: Int = 0,
        isSecret: @escaping @Sendable (String) -> Bool = { _ in true }
    ) {
        self.init(
            name: name,
            label: label,
            regex: regex,
            caseInsensitive: caseInsensitive,
            secretGroup: secretGroup,
            secretParts: { candidate in
                isSecret(candidate) ? [candidate.startIndex..<candidate.endIndex] : []
            }
        )
    }

    /// Makes a rule that picks which parts of a candidate to mask.
    public init(
        name: String,
        label: String,
        regex: String,
        caseInsensitive: Bool = false,
        secretGroup: Int = 0,
        secretParts: @escaping @Sendable (String) -> [Range<String.Index>]
    ) {
        let options: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
        do {
            self.pattern = try NSRegularExpression(pattern: regex, options: options)
        } catch {
            fatalError("Redaction rule \"\(name)\" has a bad regex: \(error)")
        }
        self.name = name
        self.label = label
        self.secretGroup = secretGroup
        self.secretParts = secretParts
    }
}
