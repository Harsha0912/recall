import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallServer

@Test func healthNeedsNoTokenAndSaysOnlyStatus() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let (status, json) = try await test.send("/v1/health")

    #expect(status == 200)
    #expect(json?.keys.sorted() == ["status"])
    #expect(json?["status"] as? String == "ok")
}

@Test func everyOtherEndpointNeedsTheToken() async throws {
    let paths = [
        "/v1/search?q=budget", "/v1/timeline", "/v1/transcript", "/v1/digest?date=2026-11-28",
        "/v1/searches", "/v1/activity",
    ]
    let test = try await TestServer.start()
    defer { test.stop() }

    for path in paths {
        let missing = try await test.send(path)
        let wrong = try await test.send(path, token: String(repeating: "0", count: 64))

        #expect(missing.status == 401, "\(path)")
        #expect(wrong.status == 401, "\(path)")
        let error = missing.json?["error"] as? [String: Any]
        #expect(error?["code"] as? String == "unauthorized", "\(path)")
    }
}

@Test func searchFindsScreenTextAndSpeech() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let (status, json) = try await test.get("/v1/search?q=budget")

    #expect(status == 200)
    #expect(json?["mode"] as? String == "keyword")
    let results = try #require(json?["results"] as? [[String: Any]])
    let kinds = results.compactMap { $0["kind"] as? String }
    #expect(kinds.filter { $0 == "screen" }.count == 1)
    #expect(kinds.filter { $0 == "audio" }.count == 2)
    #expect(results.first?["snippet"] as? String == "quarterly **budget** review numbers")
}

@Test func searchFiltersByKindAppAndSpeaker() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let audio = try await test.get("/v1/search?q=budget&kind=audio&speaker=Speaker+2")
    let screen = try await test.get("/v1/search?q=budget&app=Safari")

    let audioResults = try #require(audio.json?["results"] as? [[String: Any]])
    #expect(audioResults.count == 1)
    #expect(audioResults.first?["speaker"] as? String == "speaker 2")
    let screenResults = try #require(screen.json?["results"] as? [[String: Any]])
    #expect(screenResults.map { $0["app"] as? String } == ["Safari"])
}

@Test func badInputIsA400WithAClearMessage() async throws {
    let cases = [
        ("/v1/search", "q is required"),
        ("/v1/search?q=a&limit=0", "limit must be"),
        ("/v1/search?q=a&lmit=5", "Unknown parameter lmit"),
        ("/v1/search?q=a&kind=video", "kind must be one of"),
        ("/v1/search?q=a&mode=meaning", "is not available now"),
        ("/v1/search?q=a&since=soon", "Cannot read since=soon"),
        ("/v1/timeline?since=2h&until=3h", "since must be before until"),
        ("/v1/digest?date=../../etc", "date must look like"),
        ("/v1/digest", "date is required"),
        ("/v1/digest?date=2026-02-30", "date must be a real day"),
    ]
    let test = try await TestServer.start()
    defer { test.stop() }

    for (path, expectedText) in cases {
        let (status, json) = try await test.get(path)

        #expect(status == 400, "\(path)")
        let message = (json?["error"] as? [String: Any])?["message"] as? String ?? ""
        #expect(message.contains(expectedText), "\(path): \(message)")
    }
}

@Test func timelineMergesScreenAndSpeechNewestFirst() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let (status, json) = try await test.get("/v1/timeline?since=1h")

    #expect(status == 200)
    let entries = try #require(json?["entries"] as? [[String: Any]])
    #expect(entries.compactMap { $0["kind"] as? String } == ["audio", "screen", "audio", "screen"])
    #expect(json?["hasMore"] as? Bool == false)
}

@Test func timelineLimitIsCappedAndPagesOn() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let (_, json) = try await test.get("/v1/timeline?limit=2")

    let entries = try #require(json?["entries"] as? [[String: Any]])
    #expect(entries.count == 2)
    #expect(json?["hasMore"] as? Bool == true)
    let nextUntil = try #require(json?["nextUntil"] as? String)

    let (_, older) = try await test.get("/v1/timeline?limit=2&until=\(nextUntil)")

    let olderEntries = try #require(older?["entries"] as? [[String: Any]])
    #expect(entries.compactMap { $0["kind"] as? String } == ["audio", "screen"])
    #expect(olderEntries.compactMap { $0["kind"] as? String } == ["audio", "screen"])
    #expect(older?["hasMore"] as? Bool == false)
}

@Test func timelinePagesBackToAMomentThatStartedBeforeSince() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let since = Date(timeIntervalSince1970: (test.now.timeIntervalSince1970 - 7_200).rounded())
    for (start, text) in [(-600.0, "started before since"), (50.0, "inside")] {
        try test.database.moments.insert(
            Moment(
                timestamp: since.addingTimeInterval(start),
                appName: "Notes",
                bundleID: "com.apple.Notes",
                windowTitle: "Plan",
                text: text,
                source: .accessibility,
                updatedAt: since.addingTimeInterval(100)
            )
        )
    }
    let range = "since=\(since.ISO8601Format())&limit=1"

    let (_, json) = try await test.get(
        "/v1/timeline?\(range)&until=\(since.addingTimeInterval(200).ISO8601Format())"
    )
    let nextUntil = try #require(json?["nextUntil"] as? String)
    let (status, older) = try await test.get("/v1/timeline?\(range)&until=\(nextUntil)")

    #expect(status == 200)
    let entries = try #require(older?["entries"] as? [[String: Any]])
    #expect(entries.compactMap { $0["text"] as? String } == ["started before since"])
}

@Test func timelineReadsAWholeSecondThatHoldsMoreThanTheLimit() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    for seconds in [100.1, 100.4, 100.9, 50.0] {
        try test.database.moments.insert(
            Moment(
                timestamp: Date(timeIntervalSince1970: seconds),
                appName: "Notes",
                bundleID: "com.apple.Notes",
                windowTitle: "Plan",
                text: "at \(seconds)",
                source: .accessibility
            )
        )
    }
    let since = Date(timeIntervalSince1970: 10).ISO8601Format()
    let until = Date(timeIntervalSince1970: 300).ISO8601Format()

    let (_, json) = try await test.get("/v1/timeline?since=\(since)&until=\(until)&limit=1")

    let entries = try #require(json?["entries"] as? [[String: Any]])
    #expect(entries.compactMap { $0["text"] as? String } == ["at 100.9", "at 100.4", "at 100.1"])
    #expect(json?["hasMore"] as? Bool == true)
    #expect(json?["nextUntil"] as? String == Date(timeIntervalSince1970: 51).ISO8601Format())
}

@Test func transcriptReadsAWholeSecondThatHoldsMoreThanTheLimit() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    for seconds in [100.1, 100.4, 100.9, 200.0] {
        try test.database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: Date(timeIntervalSince1970: seconds),
                endedAt: Date(timeIntervalSince1970: seconds + 0.2),
                speaker: "me",
                text: "at \(seconds)"
            )
        )
    }
    let since = Date(timeIntervalSince1970: 10).ISO8601Format()
    let until = Date(timeIntervalSince1970: 300).ISO8601Format()

    let (_, json) = try await test.get("/v1/transcript?since=\(since)&until=\(until)&limit=1")

    let entries = try #require(json?["entries"] as? [[String: Any]])
    #expect(entries.compactMap { $0["text"] as? String } == ["at 100.1", "at 100.4", "at 100.9"])
    #expect(json?["hasMore"] as? Bool == true)
    #expect(json?["nextSince"] as? String == Date(timeIntervalSince1970: 200).ISO8601Format())
    #expect(json?["note"] == nil)
}

@Test func transcriptOmitsBudgetNoteWhenTheLimitSplitsASecond() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    for seconds in [100.0, 101.1, 101.2] {
        try test.database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: Date(timeIntervalSince1970: seconds),
                endedAt: Date(timeIntervalSince1970: seconds + 0.1),
                speaker: "me",
                text: "short"
            )
        )
    }
    let since = Date(timeIntervalSince1970: 10).ISO8601Format()
    let until = Date(timeIntervalSince1970: 300).ISO8601Format()

    let (_, json) = try await test.get("/v1/transcript?since=\(since)&until=\(until)&limit=2")

    let entries = try #require(json?["entries"] as? [[String: Any]])
    #expect(entries.count == 1)
    #expect(json?["hasMore"] as? Bool == true)
    #expect(json?["nextSince"] as? String == Date(timeIntervalSince1970: 101).ISO8601Format())
    #expect(json?["note"] == nil)
}

@Test func transcriptSaysWhenTheByteBudgetEndsThePageBeforeTheLimit() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    for index in 0..<20 {
        try test.database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: Date(timeIntervalSince1970: 10_000 + Double(index * 10)),
                endedAt: Date(timeIntervalSince1970: 10_005 + Double(index * 10)),
                speaker: "me",
                text: String(repeating: "word ", count: 200)
            )
        )
    }
    let since = Date(timeIntervalSince1970: 10_000).ISO8601Format()
    let until = Date(timeIntervalSince1970: 20_000).ISO8601Format()

    let (_, json) = try await test.get("/v1/transcript?since=\(since)&until=\(until)&limit=2000")

    let entries = try #require(json?["entries"] as? [[String: Any]])
    #expect(entries.count < 20)
    #expect(json?["hasMore"] as? Bool == true)
    #expect(json?["nextSince"] as? String != nil)
    #expect(json?["note"] as? String == RecallQueries.transcriptPageNote)
}

@Test func transcriptFiltersBySpeaker() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let (status, json) = try await test.get("/v1/transcript?speaker=ME")

    #expect(status == 200)
    let entries = try #require(json?["entries"] as? [[String: Any]])
    #expect(entries.map { $0["text"] as? String } == ["let us talk about the budget"])
}

@Test func transcriptNamesTheWindowOnScreenWhenItChanges() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    for (start, app, title) in [(1_000.0, "Safari", "Video"), (1_100.0, "Notes", "Plan")] {
        try test.database.moments.insert(
            Moment(
                timestamp: Date(timeIntervalSince1970: start),
                appName: app,
                bundleID: "com.example.\(app)",
                windowTitle: title,
                text: "on screen",
                source: .accessibility,
                updatedAt: Date(timeIntervalSince1970: start + 90)
            )
        )
    }
    for (start, text) in [(1_010.0, "that is cool"), (1_050.0, "again"), (1_120.0, "noted")] {
        try test.database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: Date(timeIntervalSince1970: start),
                endedAt: Date(timeIntervalSince1970: start + 5),
                speaker: "me",
                text: text
            )
        )
    }
    let since = Date(timeIntervalSince1970: 900).ISO8601Format()
    let until = Date(timeIntervalSince1970: 2_000).ISO8601Format()

    let (_, json) = try await test.get("/v1/transcript?since=\(since)&until=\(until)")

    let entries = try #require(json?["entries"] as? [[String: Any]])
    #expect(entries.compactMap { $0["text"] as? String } == ["that is cool", "again", "noted"])
    #expect(entries.map { $0["app"] as? String } == ["Safari", nil, "Notes"])
    #expect(entries.map { $0["windowTitle"] as? String } == ["Video", nil, "Plan"])
    #expect(entries.map { $0["sameWindow"] as? Bool } == [nil, true, nil])
}

@Test func transcriptLabelsOnlyUnambiguousSharedScreenObservationsDuringSpeech() async throws {
    let hidden = ShareFilter(bundleIDs: ["com.example.Vault"], hosts: ["bank.example"])
    let test = try await TestServer.start(claudeHidden: hidden)
    defer { test.stop() }
    let observations: [(Double, String, String?)] = [
        (101, "Notes", nil),
        (121, "Vault", nil),
        (131, "Browser", "https://bank.example/account"),
        (141, "Notes", nil),
        (142, "Mail", nil),
        (151, "Notes", nil),
    ]
    for (time, app, url) in observations {
        try test.database.moments.insert(
            Moment(
                timestamp: Date(timeIntervalSince1970: time),
                appName: app,
                bundleID: "com.example.\(app)",
                windowTitle: "\(app) title",
                url: url,
                text: "screen",
                source: .accessibility
            )
        )
    }
    for start in stride(from: 100.0, through: 150.0, by: 10.0) {
        try test.database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: Date(timeIntervalSince1970: start),
                endedAt: Date(timeIntervalSince1970: start + 5),
                speaker: "me",
                text: "speech"
            )
        )
    }
    let since = Date(timeIntervalSince1970: 90).ISO8601Format()
    let until = Date(timeIntervalSince1970: 160).ISO8601Format()
    let (_, json) = try await test.get("/v1/transcript?since=\(since)&until=\(until)")

    let entries = try #require(json?["entries"] as? [[String: Any]])
    #expect(entries.map { $0["app"] as? String } == ["Notes", nil, nil, nil, nil, "Notes"])
    #expect(entries.compactMap { $0["windowTitle"] as? String } == ["Notes title", "Notes title"])
    #expect(entries.allSatisfy { $0["sameWindow"] == nil })
}

@Test func sparseTranscriptPagesIgnoreIdleWindowsAndWithholdIncompleteLabels() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    func date(_ seconds: Int) -> Date { Date(timeIntervalSince1970: Double(seconds)) }
    func window(_ time: Int, _ name: String) throws {
        try test.database.moments.insert(
            Moment(
                timestamp: date(time),
                appName: name,
                bundleID: "example.\(name)",
                windowTitle: name,
                text: "screen",
                source: .accessibility
            )
        )
    }
    func speech(_ start: Int, _ end: Int, _ speaker: String) throws {
        try test.database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: date(start),
                endedAt: date(end),
                speaker: speaker,
                text: "line \(start)"
            )
        )
    }
    let cap = RecallQueries.transcriptWindowLimit
    try test.database.inTransaction {
        try window(101, "Notes")
        for index in 0..<cap { try window(200 + index, "Editor") }
        try window(200 + cap, "Other")
        try window(3_000_001, "Browser")
        try speech(100, 105, "sparse")
        try speech(3_000_000, 3_000_005, "sparse")
        try speech(200, 201 + cap, "busy")
    }
    let path =
        "/v1/transcript?since=\(date(90).ISO8601Format())&until=\(date(3_000_010).ISO8601Format())"
    let (_, sparse) = try await test.get(path + "&speaker=sparse")
    let lines = try #require(sparse?["entries"] as? [[String: Any]])
    #expect(lines.compactMap { $0["app"] as? String } == ["Notes", "Browser"])

    let (_, first) = try await test.get(path + "&limit=1")
    let page = try #require(first?["entries"] as? [[String: Any]])
    #expect(page.compactMap { $0["app"] as? String } == ["Notes"])
    #expect(first?["nextSince"] as? String == date(200).ISO8601Format())

    let (_, exact) = try await test.get(
        "/v1/transcript?since=\(date(200).ISO8601Format())&until=\(date(200 + cap).ISO8601Format())"
    )
    let complete = try #require(exact?["entries"] as? [[String: Any]])
    #expect(complete.compactMap { $0["app"] as? String } == ["Editor"])

    let (_, overflow) = try await test.get(path + "&speaker=busy")
    let unlabeled = try #require(overflow?["entries"] as? [[String: Any]])
    #expect(unlabeled.compactMap { $0["text"] as? String } == ["line 200"])
    #expect(
        unlabeled.allSatisfy {
            $0["app"] == nil && $0["windowTitle"] == nil && $0["sameWindow"] == nil
        }
    )
}

@Test func transcriptIgnoresScreenEvidenceAtAndAfterUntil() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    func date(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }
    try test.database.transcripts.insert(
        TranscriptRecord(stream: .mic, startedAt: date(100), endedAt: date(120), text: "speech")
    )
    for time in [110.0, 115.0] {
        try test.database.moments.insert(
            Moment(
                timestamp: date(time),
                appName: "Notes",
                bundleID: "example.Notes",
                windowTitle: "Later",
                text: "screen",
                source: .accessibility
            )
        )
    }
    let path = "/v1/transcript?since=\(date(90).ISO8601Format())&until="
    let (_, clipped) = try await test.get(path + date(110).ISO8601Format())
    let rows = try #require(clipped?["entries"] as? [[String: Any]])
    #expect(rows.compactMap { $0["text"] as? String } == ["speech"])
    #expect(rows.first?["app"] == nil && rows.first?["windowTitle"] == nil)
    let (_, full) = try await test.get(path + date(121).ISO8601Format())
    let later = try #require(full?["entries"] as? [[String: Any]])
    #expect(later.first?["windowTitle"] as? String == "Later")
}

@Test func transcriptPagesOnPastALineThatRunsIntoTheNextSecond() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    for (start, end, text) in [(1_000.0, 1_005.4, "first"), (1_005.4, 1_010.0, "second")] {
        try test.database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: Date(timeIntervalSince1970: start),
                endedAt: Date(timeIntervalSince1970: end),
                speaker: "me",
                text: text
            )
        )
    }
    let since = Date(timeIntervalSince1970: 1_000).ISO8601Format()
    let until = Date(timeIntervalSince1970: 2_000).ISO8601Format()

    let (_, first) = try await test.get("/v1/transcript?since=\(since)&until=\(until)&limit=1")
    let nextSince = try #require(first?["nextSince"] as? String)
    let (_, second) = try await test.get(
        "/v1/transcript?since=\(nextSince)&until=\(until)&limit=1"
    )

    let firstEntries = try #require(first?["entries"] as? [[String: Any]])
    let secondEntries = try #require(second?["entries"] as? [[String: Any]])
    #expect(firstEntries.compactMap { $0["text"] as? String } == ["first"])
    #expect(nextSince == Date(timeIntervalSince1970: 1_005).ISO8601Format())
    #expect(secondEntries.compactMap { $0["text"] as? String } == ["second"])
    #expect(second?["hasMore"] as? Bool == false)
    #expect(second?["note"] == nil)
}

@Test func digestIgnoresAPlaintextFileAndBuildsTheRecap() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let digests = test.folder.appendingPathComponent("digests")
    try FileManager.default.createDirectory(at: digests, withIntermediateDirectories: true)
    try "# A quiet day".write(
        to: digests.appendingPathComponent("2026-11-28.md"),
        atomically: true,
        encoding: .utf8
    )

    let (status, json) = try await test.get("/v1/digest?date=2026-11-28")

    #expect(status == 200)
    let markdown = try #require(json?["markdown"] as? String)
    #expect(markdown.hasPrefix("# Recap for 2026-11-28"))
    #expect(markdown.hasSuffix("Nothing was recorded on this day."))
    #expect(!markdown.contains("A quiet day"))
}

@Test func theRecapListsTheDaysAppsAndWindows() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    let day = formatter.string(from: test.now.addingTimeInterval(-600))

    let (status, json) = try await test.get("/v1/digest?date=\(day)")

    #expect(status == 200)
    let markdown = try #require(json?["markdown"] as? String)
    #expect(markdown.hasPrefix("# Recap for \(day)"))
    #expect(markdown.contains("- Notes: Groceries, "))
    #expect(!markdown.contains("milk eggs bread"))
    #expect(markdown.contains("## Speech"))
    #expect(!markdown.contains("budget"))
}

@Test func theRecapClipsSpeechAtBothLocalMidnights() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let start = try #require(
        Calendar.current.date(from: DateComponents(year: 2025, month: 11, day: 28))
    )
    let end = try #require(Calendar.current.date(byAdding: .day, value: 1, to: start))
    for midnight in [start, end] {
        try test.database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: midnight.addingTimeInterval(-120),
                endedAt: midnight.addingTimeInterval(120),
                speaker: "private label",
                text: "private words"
            )
        )
    }

    let (_, json) = try await test.get("/v1/digest?date=2025-11-28")
    let markdown = try #require(json?["markdown"] as? String)
    #expect(markdown.contains("- 00:00 to 00:02: 1 line"))
    #expect(markdown.contains("- 23:58 to 23:59: 1 line"))
    #expect(!markdown.contains("private"))
}

@Test func theRecapLeavesTimeAwayOutOfAWindowsMinutes() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let noon = try #require(
        Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 12))
    )
    try test.database.moments.insert(
        Moment(
            timestamp: noon,
            appName: "Xcode",
            bundleID: "com.apple.dt.Xcode",
            windowTitle: "Recall.xcodeproj",
            text: "func main",
            source: .accessibility,
            updatedAt: noon.addingTimeInterval(1_800)
        )
    )
    try test.database.moments.insert(
        Moment(
            timestamp: noon.addingTimeInterval(3_600),
            appName: "Notes",
            bundleID: "com.apple.Notes",
            windowTitle: "Groceries",
            text: "milk",
            source: .accessibility
        )
    )

    let (_, before) = try await test.get("/v1/digest?date=2026-11-20")
    try test.database.moments.recordAway(
        from: noon.addingTimeInterval(600),
        to: noon.addingTimeInterval(2_400)
    )
    let (_, after) = try await test.get("/v1/digest?date=2026-11-20")

    let full = try #require(before?["markdown"] as? String)
    let trimmed = try #require(after?["markdown"] as? String)
    #expect(full.contains("- Xcode: Recall.xcodeproj, about 35 min"))
    #expect(trimmed.contains("- Xcode: Recall.xcodeproj, about 10 min"))
}

@Test func recordingShowsWhetherRecallIsPaused() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let (_, unknown) = try await test.get("/v1/recording")
    #expect(unknown?["paused"] as? Bool == true)
    #expect(unknown?["visualRecordEnabled"] as? Bool == false)
    try test.queries.recordingControl.write(RecordingState())
    let (before, json) = try await test.get("/v1/recording")
    try test.queries.recordingControl.update { $0.paused = true }
    let (_, paused) = try await test.get("/v1/recording")

    #expect(before == 200)
    #expect(json?["paused"] as? Bool == false)
    #expect(paused?["paused"] as? Bool == true)
}

@Test func controlPausesThroughControlJSON() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let body = Data(#"{"paused": true, "callMode": true}"#.utf8)
    let (status, json) = try await test.send(
        "/v1/control",
        method: "POST",
        token: test.token,
        body: body
    )

    #expect(status == 200)
    #expect(json?["paused"] as? Bool == true)
    let saved = try test.queries.recordingControl.read()
    #expect(saved.paused && saved.callMode)
}

@Test func aBusyControlFileStillSavesThePauseInACombinedRequest() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let control = test.queries.recordingControl
    let body = Data(#"{"paused": true, "callMode": true}"#.utf8)
    try control.write(RecordingState())

    try ProcessLock.withControlLock(in: control.dataDirectory, timeout: 5) {
        #expect(throws: APIError.self) { try test.queries.control(body: body) }
    }

    #expect(try control.read() == RecordingState(paused: true))
}

@Test(arguments: [#"{"paused": 1}"#, #"{"pause": true}"#, "{}", "not json"])
func badControlBodiesAre400s(body: String) async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    try test.queries.recordingControl.write(RecordingState())

    let (status, _) = try await test.send(
        "/v1/control",
        method: "POST",
        token: test.token,
        body: Data(body.utf8)
    )

    #expect(status == 400)
    #expect(try test.queries.recordingControl.read().paused == false)
}

@Test func wrongMethodsAndUnknownPathsAreClear() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let wrongMethod = try await test.send("/v1/search?q=a", method: "POST", token: test.token)
    let unknown = try await test.get("/v1/everything")

    #expect(wrongMethod.status == 405)
    #expect(unknown.status == 404)
}

@Test func webSearchesListEachSearchOnceAtItsFirstTimeNewestFirst() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    for (offset, url) in [
        (-500.0, "https://www.google.com/search?q=Swift+actors"),
        (-400.0, "https://www.youtube.com/results?search_query=sqlcipher"),
        (-300.0, "https://example.com/not-a-search"),
        (-200.0, "https://www.google.com/search?q=swift+actors&start=10"),
    ] {
        try test.database.moments.insert(
            Moment(
                timestamp: test.now.addingTimeInterval(offset),
                appName: "Safari",
                bundleID: "com.apple.Safari",
                windowTitle: "Results",
                url: url,
                text: "results",
                source: .accessibility
            )
        )
    }

    let (status, json) = try await test.get("/v1/searches")

    #expect(status == 200)
    let searches = try #require(json?["searches"] as? [[String: Any]])
    #expect(searches.compactMap { $0["query"] as? String } == ["sqlcipher", "Swift actors"])
    #expect(searches.compactMap { $0["site"] as? String } == ["www.youtube.com", "www.google.com"])
}

@Test func recentActivityListsWindowsNewestFirstWithoutText() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let (status, json) = try await test.get("/v1/activity")

    #expect(status == 200)
    let windows = try #require(json?["windows"] as? [[String: Any]])
    #expect(windows.compactMap { $0["app"] as? String } == ["Notes", "Safari"])
    #expect(windows.compactMap { $0["windowTitle"] as? String } == ["Groceries", "Budget sheet"])
    #expect(windows.allSatisfy { $0["text"] == nil })
}

@Test func recentActivityForAFolderKeepsWindowsNamingIt() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let (_, byURL) = try await test.get("/v1/activity?cwd=/Users/sam/Code/Example")
    let (_, byTitle) = try await test.get("/v1/activity?cwd=/Users/sam/groceries/")

    let urlWindows = try #require(byURL?["windows"] as? [[String: Any]])
    let titleWindows = try #require(byTitle?["windows"] as? [[String: Any]])
    #expect(urlWindows.compactMap { $0["windowTitle"] as? String } == ["Budget sheet"])
    #expect(titleWindows.compactMap { $0["windowTitle"] as? String } == ["Groceries"])
}

@Test func searchForAFolderKeepsOnlyScreenTextFromWindowsNamingIt() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let (status, byURL) = try await test.get("/v1/search?q=budget&cwd=/Users/sam/Code/Example")
    let (_, elsewhere) = try await test.get("/v1/search?q=budget&cwd=/Users/sam/groceries")

    #expect(status == 200)
    let urlResults = try #require(byURL?["results"] as? [[String: Any]])
    let otherResults = try #require(elsewhere?["results"] as? [[String: Any]])
    #expect(urlResults.compactMap { $0["kind"] as? String } == ["screen"])
    #expect(urlResults.compactMap { $0["windowTitle"] as? String } == ["Budget sheet"])
    #expect(otherResults.isEmpty)
}

@Test func recentActivityIncludesAWindowThatGrewIntoTheRange() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    try test.database.moments.insert(
        Moment(
            timestamp: test.now.addingTimeInterval(-10_800),
            appName: "Pages",
            bundleID: "com.apple.Pages",
            windowTitle: "Long essay",
            text: "a paragraph that kept growing",
            source: .accessibility,
            updatedAt: test.now.addingTimeInterval(-60)
        )
    )

    let (_, json) = try await test.get("/v1/activity")

    let windows = try #require(json?["windows"] as? [[String: Any]])
    #expect(windows.first?["windowTitle"] as? String == "Long essay")
}

@Test func webSearchesMaskSecretsTheEscapesHidFromCapture() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let url = "https://www.google.com/search?q=card+4111+1111+1111+1111"
    let stored = Redactor().redact(url)
    try test.database.moments.insert(
        Moment(
            timestamp: test.now.addingTimeInterval(-100),
            appName: "Safari",
            bundleID: "com.apple.Safari",
            windowTitle: "Results",
            url: stored,
            text: "results",
            source: .accessibility
        )
    )

    let (_, json) = try await test.get("/v1/searches")

    #expect(stored == url)
    let searches = try #require(json?["searches"] as? [[String: Any]])
    #expect(searches.compactMap { $0["query"] as? String } == ["card [REDACTED:card]"])
}
