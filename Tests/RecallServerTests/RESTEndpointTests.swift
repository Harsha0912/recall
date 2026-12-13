import Foundation
import RecallCore
import RecallKit
import RecallStorage
import RecallTestSupport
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

@Test(arguments: [
    "/v1/search?q=budget", "/v1/timeline", "/v1/transcript", "/v1/digest?date=2026-11-28",
    "/v1/searches", "/v1/activity",
])
func everyOtherEndpointNeedsTheToken(path: String) async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let missing = try await test.send(path)
    let wrong = try await test.send(path, token: String(repeating: "0", count: 64))

    #expect(missing.status == 401)
    #expect(wrong.status == 401)
    let error = missing.json?["error"] as? [String: Any]
    #expect(error?["code"] as? String == "unauthorized")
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

@Test(arguments: [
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
])
func badInputIsA400WithAClearMessage(path: String, expectedText: String) async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let (status, json) = try await test.get(path)

    #expect(status == 400)
    let message = (json?["error"] as? [String: Any])?["message"] as? String ?? ""
    #expect(message.contains(expectedText), "\(message)")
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

@Test func transcriptFiltersBySpeaker() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let (status, json) = try await test.get("/v1/transcript?speaker=ME")

    #expect(status == 200)
    let entries = try #require(json?["entries"] as? [[String: Any]])
    #expect(entries.map { $0["text"] as? String } == ["let us talk about the budget"])
}

@Test func digestReadsTheFileAndOtherwiseBuildsARecap() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let missing = try await test.get("/v1/digest?date=2026-11-28")
    try test.digests.write("# A quiet day", day: "2026-11-28")
    let found = try await test.get("/v1/digest?date=2026-11-28")

    #expect(missing.status == 200)
    let empty = missing.json?["markdown"] as? String
    #expect(empty?.hasSuffix("Nothing was recorded on this day.") == true)
    #expect(found.status == 200)
    #expect(found.json?["markdown"] as? String == "# A quiet day")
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

@Test(arguments: [#"{"paused": 1}"#, #"{"pause": true}"#, "{}", "not json"])
func badControlBodiesAre400s(body: String) async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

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

@Test func aLongDigestFileIsCutBeforeItReachesClaude() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    try test.digests.write(String(repeating: "word ", count: 10_000), day: "2026-11-28")

    let found = try await test.get("/v1/digest?date=2026-11-28")

    let markdown = try #require(found.json?["markdown"] as? String)
    #expect(markdown.utf8.count < RecallQueries.digestLimit + 100)
    #expect(markdown.hasSuffix("(The digest was cut to fit.)"))
}

@Test func aDigestThatCannotBeDecryptedIsAnErrorNotARecap() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let digests = test.folder.appendingPathComponent("digests")
    try FileManager.default.createDirectory(at: digests, withIntermediateDirectories: true)
    try Data("# plain text".utf8).write(to: digests.appendingPathComponent("2026-11-28.md.enc"))

    let found = try await test.get("/v1/digest?date=2026-11-28")

    #expect(found.status == 500)
}

@Test func aDeletedDigestLeftOnDiskIsNeverReturnedByTheServer() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let files = LazyMediaFiles {
        try EncryptedFileStore(dataDirectory: folder, key: DatabaseKey.random())
    }
    let queries = RecallQueries(
        database: database,
        searcher: KeywordSearch(database: database),
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder,
        mediaFiles: files
    )
    let day = "2026-11-28"
    try DigestFolder(dataDirectory: folder, files: files).write("previous digest", day: day)
    let parameters = QueryParameters(["date": day])
    #expect(try queries.digest(parameters).markdown == "previous digest")
    let sealed = DigestFolder(dataDirectory: folder).fileURL(day: day)
    let manager = FileManager.default
    try manager.setAttributes([.immutable: true], ofItemAtPath: sealed.path)
    defer { try? manager.setAttributes([.immutable: false], ofItemAtPath: sealed.path) }
    let range = try #require(DigestDay.interval(of: day))
    let deleter = RecentDeleter(database: database, mediaFolder: MediaFolder(dataDirectory: folder))
    let report = try deleter.delete(from: range.start, to: range.end)
    #expect(report.fileErrors.contains { $0.contains(sealed.lastPathComponent) })
    #expect(!report.fileErrors.joined().contains(folder.path))
    try manager.removeItem(at: DigestStateFile.url(in: folder))
    #expect(!((try queries.digest(parameters)).markdown.contains("previous digest")))
    try DigestStateFile.write(DigestState(), in: folder)
    let text = try queries.digest(parameters).markdown
    #expect(text.hasPrefix("# Recap for "))
    #expect(!text.contains("previous digest"))
}
