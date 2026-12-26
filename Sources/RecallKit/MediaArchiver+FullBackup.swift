import Foundation

public struct RecordingsCount: Equatable, Sendable {
    public var waiting = 0
    public var missing = 0

    public init(waiting: Int = 0, missing: Int = 0) {
        self.waiting = waiting
        self.missing = missing
    }
}
