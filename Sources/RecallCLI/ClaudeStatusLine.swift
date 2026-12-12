import Foundation
import RecallKit

enum ClaudeStatusLine {
    static func text(for status: ClaudeStatus?) -> String {
        guard let status else {
            return "Claude:        never connected. Use Connect to Claude… in the menu, "
                + "or see the README."
        }
        let asked = status.lastCallAt.map { "last asked \(stamp($0))" } ?? "has not asked yet"
        return "Claude:        \(status.client) connected \(stamp(status.connectedAt)), \(asked)"
    }

    private static func stamp(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}
