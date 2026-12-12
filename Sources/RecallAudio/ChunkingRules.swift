import Foundation

public struct ChunkingRules: Equatable, Sendable {
    public var frameLength: TimeInterval = 0.03
    public var earliestCut: TimeInterval = 20
    public var maximumLength: TimeInterval = 30
    public var pauseLength: TimeInterval = 0.3
    public var shortestFinalChunk: TimeInterval = 1
    public var silenceGate: Float? = -50
    public var preRoll: TimeInterval = 1
    public var quietToClose: TimeInterval = 3
    public var leastSpeech: TimeInterval = 0.15
    public var gatesOnSpeech = true

    public init() {}

    public static let standard = ChunkingRules()
}
