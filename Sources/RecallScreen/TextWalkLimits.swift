/// Caps on how much of an accessibility tree one snapshot may read.
///
/// Some windows, such as a long chat or a big spreadsheet, have tens of
/// thousands of elements. Without caps one snapshot could take seconds and
/// make capture fall behind. When a cap is hit we keep what we have.
public struct TextWalkLimits: Equatable, Sendable {
    /// How many levels below the window we go. Web pages nest deeply, so this
    /// is higher than a native app needs.
    public var maxDepth: Int
    /// How many elements we visit in total.
    public var maxNodes: Int
    /// How many characters of text we keep.
    public var maxCharacters: Int
    /// How long the walk may take before we stop.
    public var maxDuration: Duration

    public init(maxDepth: Int, maxNodes: Int, maxCharacters: Int, maxDuration: Duration) {
        self.maxDepth = maxDepth
        self.maxNodes = maxNodes
        self.maxCharacters = maxCharacters
        self.maxDuration = maxDuration
    }

    /// Values that read a typical window in well under the time budget.
    public static let standard = TextWalkLimits(
        maxDepth: 60,
        maxNodes: 4000,
        maxCharacters: 50_000,
        maxDuration: .milliseconds(500)
    )
}
