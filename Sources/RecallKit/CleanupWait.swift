import Foundation

public enum SearchTyping: Equatable, Sendable {
    case none
    case text(String)
    case composing(String)
}

public struct CleanupWait: Sendable {
    package static let typingPause: TimeInterval = 3
    package static let composingPause: TimeInterval = 60

    private var last = SearchTyping.none
    private var changed: TimeInterval = 0

    public init() {}

    public mutating func isOver(_ typing: SearchTyping, at time: TimeInterval) -> Bool {
        guard typing != .none else { return true }
        guard typing == last else {
            last = typing
            changed = time
            return false
        }
        if case .composing = typing { return time - changed >= Self.composingPause }
        return time - changed >= Self.typingPause
    }
}
