import Foundation
import RecallCore
import Testing

@testable import RecallServer
@testable import RecallStorage

private let card = "4111 1111 1111 1111"
private let mask = "[REDACTED:card]"
private let utc = TimeZone(identifier: "UTC") ?? .current
private let start = Date(timeIntervalSince1970: 1_764_324_000)

private func padding(_ length: Int) -> String {
    String(repeating: "x", count: length)
}

private func moment(title: String, text: String) -> Moment {
    Moment(
        timestamp: start,
        appName: "Editor",
        bundleID: "com.example.Editor",
        windowTitle: title,
        text: text,
        source: .accessibility,
        updatedAt: start.addingTimeInterval(120)
    )
}

@Test func compactSearchMasksSecretsThatHighlightsSplit() {
    let body = String(repeating: "Pl4cEh0ld", count: 4)
    let password = "plc8kx3mq7"
    let cases = [
        (snippet: "token **ghp**_" + body, secret: body),
        (snippet: "**password**: " + password, secret: password),
    ]
    for (snippet, secret) in cases {
        let hit = SearchResult(kind: .audio, startedAt: start, snippet: snippet, speaker: "A")
        let reply = SearchReply(mode: .keyword, results: Array(repeating: hit, count: 10))

        let text = MCPSearchLines.compact(reply, timeZone: utc)

        #expect(text.hasPrefix("Rank HHMM"))
        #expect(!text.contains(secret), "\(snippet)")
    }
}

@Test func askLabelsMaskACardBeforeCuttingAtEveryLength() throws {
    var masked = 0
    for length in 0...150 {
        let label = try #require(AskTool.field(padding(length) + " " + card))
        #expect(!label.contains("4111"), "\(length)")
        if label.contains(mask) { masked += 1 }
    }
    #expect(masked > 0)
}

@Test(arguments: ["app", "title", "speaker"])
func evidenceLabelsMaskACard(field: String) {
    let hit =
        field == "speaker"
        ? SearchResult(
            kind: .audio,
            startedAt: start,
            snippet: "deploy",
            speaker: card,
            stream: "mic"
        )
        : SearchResult(
            kind: .screen,
            startedAt: start,
            snippet: "deploy",
            app: field == "app" ? card : "Editor",
            windowTitle: field == "title" ? "Order " + card : "Order"
        )

    let text = MCPSearchEvidence.text(SearchReply(mode: .keyword, results: [hit]), now: start)

    #expect(text.contains("deploy"))
    #expect(!text.contains("4111"))
}

@Test func theShortContextNoteMasksACardBeforeCuttingItsLines() {
    let title = String(repeating: "🧭", count: 78)
    let visit = WindowVisit(
        app: "Notes",
        windowTitle: title,
        url: nil,
        firstSeen: start,
        lastSeen: start.addingTimeInterval(60)
    )
    var masked = 0
    for length in 0...160 {
        let note = RecallQueries.currentContext(
            minutes: 30,
            visits: [visit],
            searches: [],
            nowLine: "Now: Notes: \(padding(length)) \(card) " + String(repeating: "z", count: 40),
            byteLimit: RecallQueries.assistantByteLimit,
            warning: "Note: recording is paused, so recent work may be missing.",
            now: start.addingTimeInterval(120),
            timeZone: utc
        )
        #expect(note.contains("Some details left out."), "\(length)")
        #expect(!note.contains("4111"), "\(length)")
        if note.contains(mask) { masked += 1 }
    }
    #expect(masked > 0)
}

@Test func projectWindowsMaskACardBeforeCuttingAtEveryLength() throws {
    var masked = 0
    for length in 0...60 {
        let note = try #require(
            RecallQueries.projectNote(
                moments: [moment(title: "atlas \(padding(length)) \(card)", text: "")],
                away: [],
                project: WeekReview.Project(name: "atlas", words: ["atlas"]),
                timeZone: utc
            )
        )
        let windows = note.windows.joined(separator: "\n")
        #expect(windows.contains("atlas"), "\(length)")
        #expect(!windows.contains("4111"), "\(length)")
        if windows.contains(mask) { masked += 1 }
    }
    #expect(masked > 0)
}

@Test func openThreadErrorsMaskACardBeforeCuttingAtEveryLength() {
    var masked = 0
    for length in 1...80 {
        let note = OpenThreadFinder.note(
            speech: [],
            moments: [moment(title: "Build", text: "Error: \(padding(length)) \(card)")],
            timeZone: utc
        )
        #expect(note.contains("Error: x"), "\(length)")
        #expect(!note.contains("4111"), "\(length)")
        if note.contains(mask) { masked += 1 }
    }
    #expect(masked > 0)
}
