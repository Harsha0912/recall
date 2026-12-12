import Foundation
import RecallCore
import RecallKit
import Testing

private let minute = 60

private func moments(
    from start: Int,
    to end: Int,
    every step: Int,
    app: String,
    title: String,
    url: String? = nil
) -> [Moment] {
    stride(from: start, through: end, by: step).map { second in
        Moment(
            timestamp: Date(timeIntervalSince1970: 1_795_824_000 + Double(second)),
            appName: app,
            bundleID: "com.example.\(app)",
            windowTitle: title,
            url: url,
            text: "some text",
            source: .accessibility
        )
    }
}

private func coding(from start: Int, to end: Int, every step: Int = 30) -> [Moment] {
    moments(from: start, to: end, every: step, app: "Xcode", title: "SessionSplitter.swift")
}

private func email(from start: Int, to end: Int, every step: Int = 30) -> [Moment] {
    moments(from: start, to: end, every: step, app: "Mail", title: "Inbox")
}

struct SessionSplitCase: Sendable, CustomTestStringConvertible {
    let label: String
    let moments: [Moment]
    let sizes: [Int]

    var testDescription: String { label }
}

let sessionSplitCases: [SessionSplitCase] = [
    SessionSplitCase(
        label: "an idle gap over 10 minutes splits",
        moments: coding(from: 0, to: 5 * minute) + coding(from: 20 * minute, to: 25 * minute),
        sizes: [11, 11]
    ),
    SessionSplitCase(
        label: "one steady task over 30 minutes stays one session",
        moments: coding(from: 0, to: 35 * minute, every: minute),
        sizes: [36]
    ),
    SessionSplitCase(
        label: "a switch from coding to email splits",
        moments: coding(from: 0, to: 9 * minute + 30) + email(from: 10 * minute, to: 20 * minute),
        sizes: [20, 21]
    ),
    SessionSplitCase(
        label: "a one minute detour inside a task is absorbed",
        moments: coding(from: 0, to: 10 * minute, every: 2 * minute)
            + email(from: 11 * minute, to: 12 * minute, every: 10)
            + coding(from: 14 * minute, to: 24 * minute, every: 2 * minute),
        sizes: [19]
    ),
    SessionSplitCase(
        label: "a fragment under 3 minutes is merged",
        moments: coding(from: 0, to: 9 * minute + 30)
            + email(from: 10 * minute, to: 11 * minute + 30),
        sizes: [24]
    ),
    SessionSplitCase(
        label: "empty input",
        moments: [],
        sizes: []
    ),
]

@Test(arguments: sessionSplitCases)
func splitsMomentsIntoSessions(_ testCase: SessionSplitCase) {
    let sessions = SessionSplitter.split(testCase.moments)

    #expect(sessions.map(\.momentIDs.count) == testCase.sizes)
    #expect(sessions.flatMap(\.momentIDs) == testCase.moments.map(\.id))
    for session in sessions {
        #expect(session.start <= session.end)
    }
}

@Test func switchSessionsStartAndEndAtTheirMoments() {
    let input = coding(from: 0, to: 9 * minute + 30) + email(from: 10 * minute, to: 20 * minute)

    let sessions = SessionSplitter.split(input)

    #expect(sessions.map(\.start) == [input[0].timestamp, input[20].timestamp])
    #expect(sessions.map(\.end) == [input[19].timestamp, input[40].timestamp])
    #expect(sessions.map(\.name) == ["sessionsplitter swift", "inbox"])
}

@Test func namesASessionByItsTopTitleTokens() {
    let review = moments(
        from: 0,
        to: 5 * minute,
        every: minute,
        app: "Safari",
        title: "Budget plan review",
        url: "https://docs.example.com/a"
    )
    let hiring = moments(
        from: 6 * minute,
        to: 9 * minute,
        every: minute,
        app: "Safari",
        title: "Budget plan hiring",
        url: "https://docs.example.com/b"
    )

    let sessions = SessionSplitter.split(review + hiring)

    #expect(sessions.map(\.name) == ["budget plan review"])
}

@Test func aSessionNameLeavesOutTheBrowserAndProfile() {
    let input = moments(
        from: 0,
        to: 5 * minute,
        every: minute,
        app: "Google Chrome",
        title: "Budget plan - Google Chrome - anjali"
    )

    #expect(SessionSplitter.split(input).map(\.name) == ["budget plan"])
}
