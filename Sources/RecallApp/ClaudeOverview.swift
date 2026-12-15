import Foundation
import RecallKit

struct ClaudeOverview: Equatable {
    struct ToolUse: Equatable, Identifiable {
        var tool: String
        var calls: Int
        var bytes: Int

        var id: String { tool }
        var title: String { ClaudeOverview.title(forTool: tool) }
    }

    enum Notice: Equatable {
        case unreadable
        case neverConnected

        var title: String {
            switch self {
            case .unreadable: "Recall could not read what Claude asked"
            case .neverConnected: "Claude is not connected"
            }
        }

        var message: String {
            switch self {
            case .unreadable:
                "Close this window and open it again. If it keeps happening, check the Recall menu."
            case .neverConnected:
                "Connect Claude Code to let it ask Recall about your day. Each question it asks shows up here."
            }
        }

        var systemImage: String {
            switch self {
            case .unreadable: "exclamationmark.triangle"
            case .neverConnected: "powerplug"
            }
        }
    }

    var client: String
    var connectedAt: Date
    var lastAskedAt: Date?
    var summary: String?
    var tools: [ToolUse]

    init(status: ClaudeStatus, now: Date, calendar: Calendar = .current) {
        client = status.client
        connectedAt = status.connectedAt
        let receipt = status.receiptToday(now: now, calendar: calendar)
        lastAskedAt = receipt == nil ? nil : status.lastCallAt
        summary = receipt?.line
        let used = (receipt?.tools ?? [:]).map { tool, tally in
            ToolUse(tool: tool, calls: tally.calls, bytes: tally.bytes)
        }
        tools = used.sorted { ($1.calls, $0.tool) < ($0.calls, $1.tool) }
    }

    static func notice(hasRead: Bool, failed: Bool, overview: ClaudeOverview?) -> Notice? {
        if failed { return .unreadable }
        guard hasRead, overview == nil else { return nil }
        return .neverConnected
    }

    static func title(forTool tool: String) -> String {
        switch tool {
        case "search": "Searched your history"
        case "get_timeline": "Read your timeline"
        case "get_transcript": "Read a transcript"
        case "get_digest": "Read a summary of your day"
        case "get_web_searches": "Looked at your web searches"
        case "get_recent_activity": "Looked at your recent activity"
        case "get_current_context": "Looked at what is on your screen now"
        case "get_recent_errors": "Looked at recent errors"
        default: tool
        }
    }

    static func times(_ calls: Int) -> String {
        calls == 1 ? "1 time" : "\(calls) times"
    }

    static func size(_ bytes: Int) -> String {
        Int64(bytes).formatted(.byteCount(style: .file))
    }
}
