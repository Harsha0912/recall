import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallServer

private let utc = TimeZone(identifier: "UTC") ?? .current
private let start = Date(timeIntervalSince1970: 1_764_324_000)

private func said(
    _ minute: Double,
    _ speaker: String?,
    _ text: String,
    stream: AudioStream = .system
) -> TranscriptRecord {
    TranscriptRecord(
        stream: stream,
        startedAt: start.addingTimeInterval(minute * 60),
        endedAt: start.addingTimeInterval(minute * 60 + 5),
        speaker: speaker,
        text: text
    )
}

private func lines(_ note: String) -> [String] {
    note.split(separator: "\n").dropFirst().map(String.init)
}

@Test(arguments: [
    "I'll send the draft tonight.",
    "I\u{2019}ll call the vendor tomorrow morning.",
    "I will book the room for Monday.",
    "Can you check the budget numbers?",
    "We should follow up with legal.",
    "Let me look into the crash.",
    "Next step is to rotate the logs.",
    "What time does the launch start?",
])
func openThreadFinderKeepsPromisesAndQuestions(text: String) {
    #expect(OpenThreadFinder.isOpen(text))
}

@Test(arguments: [
    "The sender address bounced again.",
    "That fix was a godsend for us.",
    "I sent the draft last night.",
    "Can you hear me okay?",
    "Hi, how are you doing today?",
    "It rained all day, you know?",
    "That was the plan, right?",
    "Let me in.",
    "Sounds good to me.",
    "Let us talk about the budget.",
])
func openThreadFinderRejectsSmallTalkAndLookAlikes(text: String) {
    #expect(!OpenThreadFinder.isOpen(text))
}

@Test func openThreadsQuoteTheSentenceWithSpeakerLabelAndTimeNewestFirst() {
    let speech = [
        said(1, "Speaker 2", "Thanks for joining. Can you send me the slides by Friday?"),
        said(2, "Me", "Sure. I'll send them tonight.", stream: .mic),
        said(3, nil, "Can you hear me okay?", stream: .mic),
        said(4, "Speaker 2", "Great, thanks a lot."),
        said(5, nil, "What time does the launch start?"),
        said(6, "Speaker 3", "What time does the launch start?"),
    ]

    let note = OpenThreadFinder.note(speech: speech, timeZone: utc)

    #expect(note.hasPrefix("Possible follow-ups"))
    #expect(note.contains("times in \(utc.identifier)"))
    #expect(
        lines(note) == [
            "10:06 Speaker 3 (system): \"What time does the launch start?\"",
            "10:02 Me (mic): \"I'll send them tonight.\"",
            "10:01 Speaker 2 (system): \"Can you send me the slides by Friday?\"",
        ]
    )
}

@Test func openThreadsKeepFiveLinesAndOneThousandBytes() {
    let plain = (0..<8).map { said(Double($0), "Me", "I'll send report \($0) today.") }
    let note = OpenThreadFinder.note(speech: plain, timeZone: utc)
    #expect(lines(note).count == 6)
    #expect(lines(note).first == "10:07 Me (system): \"I'll send report 7 today.\"")
    #expect(lines(note).last == "3 more left out.")

    let wide = (0..<5).map { index in
        said(Double(index), "Me", "I'll send deck \(index) " + String(repeating: "😀", count: 90))
    }
    let capped = OpenThreadFinder.note(speech: wide, timeZone: utc)
    #expect(capped.utf8.count <= OpenThreadFinder.byteLimit)
    #expect(lines(capped).count < 5)
    #expect(capped.hasSuffix("more left out."))
}

@Test func openThreadsRedactBeforeCuttingTheLine() {
    let key = "AKIA" + String(repeating: "X", count: 16)
    let text = "Let me paste " + String(repeating: "word ", count: 12) + key + "."

    let note = OpenThreadFinder.note(speech: [said(0, "Me", text)], timeZone: utc)

    #expect(lines(note).count == 1)
    #expect(!note.contains("AKIA"))
    #expect(!note.contains("XXXX"))
}

@Test func openThreadsListOnlyErrorsWithNoSearchOrReadingAfterThem() {
    func screen(_ minute: Double, _ app: String, _ text: String) -> Moment {
        Moment(
            timestamp: start.addingTimeInterval(minute * 60),
            appName: app,
            bundleID: "",
            windowTitle: "",
            text: text,
            source: .accessibility
        )
    }
    let moments = [
        screen(20, "Xcode", "/Users/sam/App.swift:3:1: error: cannot find 'x' in scope"),
        screen(4, "Terminal", "npm ERR! code ENOENT"),
        screen(0, "Terminal", "npm ERR! code ENOENT"),
    ]
    let searches = [
        WebSearchList.Search(
            query: "npm error",
            site: "www.google.com",
            searchedAt: start.addingTimeInterval(660)
        ),
        WebSearchList.Search(
            query: "swift cannot find in scope",
            site: "www.google.com",
            searchedAt: start.addingTimeInterval(1_320)
        ),
    ]

    let note = OpenThreadFinder.note(
        speech: [],
        moments: moments,
        searches: searches,
        timeZone: utc
    )

    #expect(
        lines(note) == [
            "10:04 Terminal error, first seen at 10:00. "
                + "No search or minute on one page found in available records "
                + "within 10 min of first sighting: npm ERR! code ENOENT"
        ]
    )
}

@Test func openThreadsLeaveTheDecisionToTheAgent() {
    let instructions = MCPServer.instructions(timeZone: utc)
    #expect(instructions.contains("you can use get_open_threads"))
    let note = OpenThreadFinder.note(
        speech: [said(0, "Speaker 2", "Do not send the email.")],
        timeZone: utc
    )
    #expect(note.contains("Verify what remains open"))
    #expect(note.contains("Do not send the email."))
}

@Test func openThreadsSayWhenNoCandidateMatches() {
    #expect(
        OpenThreadFinder.note(speech: [said(0, "Me", "Sounds good to me.")], timeZone: utc)
            == "No follow-up candidates matched the rules in that time."
    )
}

private func callOpenThreads(_ server: MCPServer, _ arguments: String) async throws
    -> (text: String, isError: Bool)
{
    let message =
        #"{"jsonrpc":"2.0","id":1,"method":"tools/call","#
        + #""params":{"name":"get_open_threads","arguments":"# + arguments + "}}"
    let reply = try #require(await server.handle(Data(message.utf8)))
    let json = try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
    let result = try #require(json["result"] as? [String: Any])
    let content = result["content"] as? [[String: Any]]
    return (content?.first?["text"] as? String ?? "", result["isError"] as? Bool == true)
}

@Test func getOpenThreadsLooksBackOneHourAndRedacts() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    for (age, text) in [
        (600.0, "Can you charge card 4111111111111111 for the budget?"),
        (7_200, "I'll send the old plan tomorrow."),
    ] {
        try test.database.transcripts.insert(
            TranscriptRecord(
                stream: .system,
                startedAt: test.now.addingTimeInterval(-age),
                endedAt: test.now.addingTimeInterval(-age + 5),
                speaker: "speaker 2",
                text: text
            )
        )
    }
    let server = MCPServer(queries: test.queries)

    let recent = try await callOpenThreads(server, "{}")
    let tooWide = try await callOpenThreads(server, #"{"since":"5h"}"#)

    #expect(!recent.isError)
    #expect(recent.text.contains(#"speaker 2 (system): "Can you charge card"#))
    #expect(!recent.text.contains("4111111111111111"))
    #expect(!recent.text.contains("old plan"))
    #expect(!recent.text.contains("budget looks fine"))
    #expect(recent.text.utf8.count <= OpenThreadFinder.byteLimit)
    #expect(tooWide.isError)
    #expect(tooWide.text == "since must be at most 4h before until.")
}
