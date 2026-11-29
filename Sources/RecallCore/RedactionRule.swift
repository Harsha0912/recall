import Foundation

/// One kind of secret the `Redactor` knows how to find and mask.
///
/// A rule is a regular expression plus an optional check. The regex finds
/// candidates, and the check throws out false alarms, such as a long number
/// that fails the card checksum. Keeping each rule small and named means you
/// can add a new one without reading the others.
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

    /// Returns true when a candidate really is a secret.
    public let isSecret: @Sendable (String) -> Bool

    /// The text that replaces a secret.
    public var mask: String { "[REDACTED:\(label)]" }

    /// Makes a rule. `regex` must be a valid pattern; a typo here is a bug in
    /// our code, so the program stops loudly instead of silently skipping it.
    public init(
        name: String,
        label: String,
        regex: String,
        caseInsensitive: Bool = false,
        secretGroup: Int = 0,
        isSecret: @escaping @Sendable (String) -> Bool = { _ in true }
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
        self.isSecret = isSecret
    }
}
