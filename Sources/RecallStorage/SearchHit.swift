import Foundation
import RecallCore

public struct SearchHit: Equatable, Sendable {
    public var moment: Moment

    public var snippet: String

    public init(moment: Moment, snippet: String) {
        self.moment = moment
        self.snippet = snippet
    }
}
