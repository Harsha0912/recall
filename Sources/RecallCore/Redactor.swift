/// Masks secrets in captured text before it reaches the database.
///
/// Card numbers, API keys, private keys and passwords should never be saved,
/// even encrypted. Redacting before storage means a leaked database or a bad
/// search result cannot expose them.
///
/// For now this returns the text unchanged. The `redactor` branch fills in the
/// real rules. Other code can already call it, so nothing else has to change
/// when the rules land.
public struct Redactor: Sendable {
    public init() {}

    /// Returns `text` with secrets replaced by a mask.
    public func redact(_ text: String) -> String {
        text
    }
}
