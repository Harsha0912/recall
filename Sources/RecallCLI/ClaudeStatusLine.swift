import Foundation
import RecallKit

enum ClaudeStatusLine {
    static func text(for status: ClaudeStatus?) -> String {
        guard let status else {
            return "Claude:        never connected. In Recall, go to Settings > "
                + "AI Apps on This Mac > Connect to Claude Code…, or see the README."
        }
        let asked = status.lastCallAt.map { "last asked \(stamp($0))" } ?? "has not asked yet"
        return "Claude:        \(status.client) connected \(stamp(status.connectedAt)), \(asked)"
    }

    static func receiptLines(for status: ClaudeStatus?, now: Date) -> [String] {
        guard let receipt = status?.receiptToday(now: now) else { return [] }
        let tools = receipt.tools.sorted { $0.key < $1.key }.map { name, tally in
            "  \(name): \(tally.calls) \(tally.calls == 1 ? "call" : "calls"), \(tally.bytes) bytes"
        }
        return [receipt.line] + tools
    }

    private static func stamp(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}
