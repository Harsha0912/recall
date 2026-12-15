import Foundation
import RecallKit
import Testing

@testable import RecallApp

private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
    return calendar
}()

private let morning = Date(timeIntervalSince1970: 1_800_000_000)

private func busyStatus() -> ClaudeStatus {
    var status = ClaudeStatus(client: "claude-code", connectedAt: morning)
    status.record(tool: "get_current_context", bytes: 1_800, at: morning, calendar: utc)
    status.record(tool: "search", bytes: 2_000, at: morning, calendar: utc)
    status.record(tool: "get_digest", bytes: 900, at: morning, calendar: utc)
    status.record(tool: "search", bytes: 1_400, at: morning.addingTimeInterval(60), calendar: utc)
    return status
}

@Test func claudePageListsTodaysQuestionsMostAskedFirst() {
    let overview = ClaudeOverview(status: busyStatus(), now: morning, calendar: utc)
    #expect(overview.client == "claude-code")
    #expect(overview.connectedAt == morning)
    #expect(overview.lastAskedAt == morning.addingTimeInterval(60))
    #expect(overview.summary == "Claude asked 4 times today, about 1.5k tokens")
    #expect(
        overview.tools == [
            ClaudeOverview.ToolUse(tool: "search", calls: 2, bytes: 3_400),
            ClaudeOverview.ToolUse(tool: "get_current_context", calls: 1, bytes: 1_800),
            ClaudeOverview.ToolUse(tool: "get_digest", calls: 1, bytes: 900),
        ]
    )
}

@Test func claudePageIsEmptyWhenClaudeAskedNothingToday() {
    let tomorrow = morning.addingTimeInterval(86_400)
    let overview = ClaudeOverview(status: busyStatus(), now: tomorrow, calendar: utc)
    #expect(overview.summary == nil)
    #expect(overview.lastAskedAt == nil)
    #expect(overview.tools.isEmpty)
    #expect(overview.client == "claude-code")
}

@Test func claudePageNoticeSaysWhatToDo() {
    let overview = ClaudeOverview(status: busyStatus(), now: morning, calendar: utc)
    #expect(ClaudeOverview.notice(hasRead: false, failed: false, overview: nil) == nil)
    #expect(ClaudeOverview.notice(hasRead: true, failed: false, overview: nil) == .neverConnected)
    #expect(ClaudeOverview.notice(hasRead: true, failed: true, overview: overview) == .unreadable)
    #expect(ClaudeOverview.notice(hasRead: true, failed: false, overview: overview) == nil)
}

@Test(arguments: [
    ("search", "Searched your history"),
    ("get_current_context", "Looked at what is on your screen now"),
    ("get_transcript", "Read a transcript"),
    ("a_new_tool", "a_new_tool"),
])
func claudeToolsReadInPlainWords(tool: String, title: String) {
    #expect(ClaudeOverview.title(forTool: tool) == title)
}

@Test func claudeCountsReadPlainly() {
    #expect(ClaudeOverview.times(1) == "1 time")
    #expect(ClaudeOverview.times(3) == "3 times")
}
