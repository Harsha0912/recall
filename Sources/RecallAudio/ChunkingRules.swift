import Foundation

public struct ChunkingRules: Equatable, Sendable {
    public var frameLength: TimeInterval = 0.03
    public var earliestCut: TimeInterval = 20
    public var maximumLength: TimeInterval = 30
    public var pauseLength: TimeInterval = 0.3
    public var shortestFinalChunk: TimeInterval = 1
    public var silenceGate: Float? = -50

    public init() {}

    public static let standard = ChunkingRules()
}
