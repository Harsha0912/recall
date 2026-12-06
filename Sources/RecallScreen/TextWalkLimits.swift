public struct TextWalkLimits: Equatable, Sendable {
    public var maxDepth: Int
    public var maxNodes: Int
    public var maxCharacters: Int
    public var maxDuration: Duration

    public init(maxDepth: Int, maxNodes: Int, maxCharacters: Int, maxDuration: Duration) {
        self.maxDepth = maxDepth
        self.maxNodes = maxNodes
        self.maxCharacters = maxCharacters
        self.maxDuration = maxDuration
    }

    public static let standard = TextWalkLimits(
        maxDepth: 60,
        maxNodes: 4000,
        maxCharacters: 50_000,
        maxDuration: .milliseconds(500)
    )
}
