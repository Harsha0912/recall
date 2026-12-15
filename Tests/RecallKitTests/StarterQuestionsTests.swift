import Foundation
import Testing

@testable import RecallKit

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func cluster(_ label: String) -> ReadingCluster {
    ReadingCluster(
        label: label,
        queries: [label],
        count: 1,
        lastSearched: now,
        score: 1,
        pages: [],
        dwell: 0
    )
}

private func session(_ name: String, endsMinutesAgo: Double = 0) -> WorkSession {
    let end = now.addingTimeInterval(-endsMinutesAgo * 60)
    return WorkSession(start: end.addingTimeInterval(-600), end: end, momentIDs: [], name: name)
}

@Test func emptyInputGivesNoQuestions() {
    #expect(StarterQuestions.make(clusters: [], sessions: []).isEmpty)
}

@Test func questionsAlternateReadingAndSessions() {
    let questions = StarterQuestions.make(
        clusters: [cluster("swift actors"), cluster("sqlite fts")],
        sessions: [session("recall menu tests")]
    )
    let expected = [
        "What did I find out about swift actors?",
        "Where did I leave off on recall menu tests?",
        "What did I find out about sqlite fts?",
    ]

    #expect(questions == expected)
}

@Test func atMostThreeQuestions() {
    let questions = StarterQuestions.make(
        clusters: ["one", "two", "three"].map(cluster),
        sessions: ["four", "five"].map { session($0) }
    )

    #expect(questions.count == StarterQuestions.limit)
}

@Test func newestSessionComesFirst() {
    let questions = StarterQuestions.make(
        clusters: [],
        sessions: [session("old work", endsMinutesAgo: 90), session("new work")]
    )

    #expect(questions.first == "Where did I leave off on new work?")
}

@Test func blankAndRepeatedTopicsAreSkipped() {
    let questions = StarterQuestions.make(
        clusters: [cluster("  "), cluster("Swift Actors")],
        sessions: [session("swift actors"), session("billing")]
    )
    let expected = [
        "What did I find out about Swift Actors?",
        "Where did I leave off on billing?",
    ]

    #expect(questions == expected)
}

@Test func longTopicsAreCutToEightyCharacters() {
    let topic = Array(repeating: "concurrency", count: 12).joined(separator: " ")
    let questions = StarterQuestions.make(clusters: [cluster(topic)], sessions: [session(topic)])

    #expect(questions.count == 1)
    #expect(questions.allSatisfy { $0.count <= StarterQuestions.maximumLength })
    #expect(questions.first?.hasPrefix("What did I find out about concurrency") == true)
    #expect(questions.first?.hasSuffix("concurrency…?") == true)
}
