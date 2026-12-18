import Foundation

public struct ReplayCutRules: Equatable, Sendable {
    public var pauseLength: TimeInterval = 0.3
    public var followOnLength: TimeInterval = 1
    public var shortestChunk: TimeInterval = 1
    public var waitLimit: TimeInterval = 5
    public var spacing: TimeInterval = 10

    public init() {}

    public static let standard = ReplayCutRules()
}
