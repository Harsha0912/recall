import Foundation
import RecallCore

/// One search result: the moment that matched and a short piece of its text
/// with the matching words highlighted.
public struct SearchHit: Equatable, Sendable {
    public var moment: Moment

    /// A few words around the match. Matching words sit between
    /// `MomentStore.highlightStart` and `MomentStore.highlightEnd`.
    public var snippet: String

    public init(moment: Moment, snippet: String) {
        self.moment = moment
        self.snippet = snippet
    }
}
