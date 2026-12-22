import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallServer

private let marker = "wexlaborintquad"

private func localDay(_ date: Date) -> String {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = "yyyy-MM-dd"
    return format.string(from: date)
}

private func saveNote(_ test: TestServer) throws {
    let start = test.now.addingTimeInterval(-900)
    var note = MeetingNote(
        id: "note-\(marker)",
        app: "webex",
        start: start,
        end: start + 300,
        createdAt: start + 300,
        editedAt: start + 300,
        title: "\(marker) budget title"
    )
    note.content.participants = "\(marker) budget guest"
    note.content.notes = "\(marker) budget notes error failed TODO"
    note.content.lines = [
        MeetingNote.Line(section: "todos", text: "\(marker) budget line"),
        MeetingNote.Line(
            section: "todos",
            text: "\(marker) budget quote",
            source: MeetingNote.Source(recordID: nil, time: start, stream: "Microphone")
        ),
    ]
    try test.database.meetingNotes.save(note, isStored: false)
}

@Test func noAIToolCanReadSavedMeetingNotes() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    try saveNote(test)
    try test.database.moments.insert(
        Moment(
            timestamp: test.now.addingTimeInterval(-700),
            appName: "Notes",
            bundleID: "com.apple.Notes",
            windowTitle: "Control",
            text: "\(marker) control",
            source: .accessibility
        )
    )
    let tools = MCPTools(queries: test.queries, dataFolder: test.folder.path)
    let from = test.now.addingTimeInterval(-3_600).ISO8601Format()
    let until = test.now.ISO8601Format()
    let day = localDay(test.now.addingTimeInterval(-900))
    var answered = Set<String>()
    for name in MCPTools.names {
        for query in [marker, "budget", "meeting notes"] {
            for arguments: [String: JSONValue] in [
                [:], ["q": .string(query)], ["query": .string(query)],
                ["question": .string("What did I write about \(query)?")],
                ["since": .string(from), "until": .string(until)],
                ["date": .string(day)],
                ["q": .string(query), "since": .string(from), "format": .string("evidence")],
            ] {
                let reply = await tools.call(name, arguments: arguments)
                let text = String(decoding: try JSONEncoder().encode(reply), as: UTF8.self)
                    .replacingOccurrences(of: "**", with: "")
                if !text.contains("\"isError\":true") { answered.insert(name) }
                #expect(!text.contains("\(marker) budget"), "\(name) \(arguments.keys)")
            }
        }
    }
    #expect(Set(MCPTools.names).subtracting(answered) == [])
    for name in ["search", AskTool.name] {
        let reply = await tools.call(name, arguments: ["q": .string(marker)])
        let text = String(decoding: try JSONEncoder().encode(reply), as: UTF8.self)
            .replacingOccurrences(of: "**", with: "")
        #expect(!text.contains("\"isError\":true"), "\(name)")
        #expect(text.contains("\(marker) control"), "\(name)")
        #expect(!text.contains("\(marker) budget"), "\(name)")
    }
}

@Test func theLocalServerNeverReturnsSavedMeetingNotes() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    try saveNote(test)
    let from = test.now.addingTimeInterval(-3_600).ISO8601Format()
    let until = test.now.ISO8601Format()
    let day = localDay(test.now.addingTimeInterval(-900))
    let at = test.now.addingTimeInterval(-800).ISO8601Format()
    var answered = Set<String>()
    for path in [
        "search", "timeline", "transcript", "digest", "apps", "activity", "searches", "speakers",
        "search/modes", "frames", "frame", "context", "recording", "meetings", "notes",
        "meeting-notes",
    ] {
        for query in [
            "", "?q=\(marker)", "?q=budget", "?since=\(from)&until=\(until)", "?limit=50",
            "?at=\(at)", "?date=\(day)",
        ] {
            let reply = try await test.fetch(
                "/v1/\(path)\(query)",
                method: "GET",
                token: test.token,
                body: nil
            )
            let text = String(decoding: reply.body, as: UTF8.self)
                .replacingOccurrences(of: "**", with: "")
            if reply.status == 200 { answered.insert(path) }
            #expect(!text.contains("\(marker) budget"), "\(path)\(query)")
        }
    }
    let expected: Set = [
        "search", "timeline", "transcript", "digest", "apps", "activity", "searches", "speakers",
        "search/modes", "frames", "context", "recording",
    ]
    #expect(expected.subtracting(answered) == [])
    #expect(answered.isDisjoint(with: ["meetings", "notes", "meeting-notes"]))
}
