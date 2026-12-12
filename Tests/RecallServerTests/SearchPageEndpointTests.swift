import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallServer

@Test(arguments: [
    "/v1/apps", "/v1/speakers", "/v1/search/modes", "/v1/frames", "/v1/frame?id=1",
    "/v1/context?at=1h", "/v1/recording",
])
func theSearchPageEndpointsNeedTheToken(path: String) async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let missing = try await test.send(path)
    let wrong = try await test.send(path, token: String(repeating: "0", count: 64))

    #expect(missing.status == 401)
    #expect(wrong.status == 401)
}

@Test func appsAndSpeakersListWhatWasSeenNewestFirst() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let apps = try await test.get("/v1/apps")
    let speakers = try await test.get("/v1/speakers?limit=1")

    #expect(apps.status == 200)
    #expect(apps.json?["names"] as? [String] == ["Notes", "Safari"])
    #expect(speakers.json?["names"] as? [String] == ["speaker 2"])
}

@Test func modesSayWhatRunsNow() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let (status, json) = try await test.get("/v1/search/modes")

    #expect(status == 200)
    #expect(json?["modes"] as? [String] == ["keyword"])
}

@Test func contextGivesTheScreenTextThenAndTheSpeechAround() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let at = ISO8601DateFormatter().string(from: test.now.addingTimeInterval(-1_000))

    let later = ISO8601DateFormatter().string(from: test.now.addingTimeInterval(-600))

    let narrow = try await test.get("/v1/context?at=\(at)")
    let wide = try await test.get("/v1/context?at=\(later)&span=400")

    #expect(narrow.status == 200)
    let moment = narrow.json?["moment"] as? [String: Any]
    #expect(moment?["app"] as? String == "Safari")
    #expect(moment?["text"] as? String == "quarterly budget review numbers")
    let narrowSpeech = (narrow.json?["transcript"] as? [String: Any])?["entries"] as? [Any]
    #expect(narrowSpeech?.count == 0)
    let wideSpeech = (wide.json?["transcript"] as? [String: Any])?["entries"] as? [[String: Any]]
    #expect(wideSpeech?.map { $0["speaker"] as? String } == ["me", "speaker 2"])
}

@Test func contextBeforeAnythingWasSavedHasNoMoment() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let (status, json) = try await test.get("/v1/context?at=2020-01-01")

    #expect(status == 200)
    #expect(json?["moment"] == nil)
}

@Test func contextLeavesOutScreenTextLastSeenLongBefore() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let format = ISO8601DateFormatter()
    let afterNotes = format.string(from: test.now.addingTimeInterval(60))
    let muchLater = format.string(from: test.now.addingTimeInterval(600))

    let stale = try await test.get("/v1/context?at=\(afterNotes)")
    try test.database.moments.insert(
        Moment(
            timestamp: test.now.addingTimeInterval(-500),
            appName: "Messages",
            bundleID: "com.apple.MobileSMS",
            windowTitle: "Chat",
            text: "a reply that kept growing",
            source: .accessibility,
            updatedAt: test.now.addingTimeInterval(30)
        )
    )
    let growing = try await test.get("/v1/context?at=\(muchLater)")

    #expect(stale.status == 200)
    #expect(stale.json?["moment"] == nil)
    let moment = growing.json?["moment"] as? [String: Any]
    #expect(moment?["text"] as? String == "a reply that kept growing")
}

@Test(arguments: [
    ("/v1/apps?limit=0", "limit must be"),
    ("/v1/apps?app=x", "Unknown parameter app"),
    ("/v1/search/modes?q=x", "Unknown parameter q"),
    ("/v1/context", "at is required"),
    ("/v1/context?at=soon", "Cannot read at=soon"),
    ("/v1/context?at=1h&span=0", "span must be"),
    ("/v1/frames?since=1h&until=2h", "since must be before until"),
    ("/v1/frames?display=main", "display must be"),
    ("/v1/frame", "Pass either id"),
    ("/v1/frame?id=1&at=1h", "Pass either id"),
    ("/v1/frame?id=abc", "id must be"),
    ("/v1/frame?id=-4", "id must be"),
])
func badSearchPageInputIsA400(path: String, expectedText: String) async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let (status, json) = try await test.get(path)

    #expect(status == 400)
    let text = (json?["error"] as? [String: Any])?["message"] as? String ?? ""
    #expect(text.contains(expectedText), "\(text)")
}

@Test func theFrameEndpointReturnsAPictureOfASeededSegment() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let start = test.now.addingTimeInterval(-1_100)
    let times = await test.seedVideo(start: start)
    #expect(times.count == 4)

    let since = ISO8601DateFormatter().string(from: start.addingTimeInterval(-60))
    let list = try await test.get("/v1/frames?since=\(since)&limit=3")
    let frames = try #require(list.json?["frames"] as? [[String: Any]])
    #expect(frames.count == 3)
    #expect(list.json?["hasMore"] as? Bool == true)
    #expect(frames.first?.keys.sorted() == ["capturedAt", "displayID", "id"])
    let id = try #require(frames[1]["id"] as? Int)

    let byID = try await test.fetch("/v1/frame?id=\(id)", token: test.token)
    let at = ISO8601DateFormatter().string(from: start.addingTimeInterval(0.4))
    let byTime = try await test.fetch("/v1/frame?at=\(at)", token: test.token)

    #expect(byID.status == 200)
    #expect(byID.headers["content-type"] == "image/jpeg")
    #expect(byID.body.prefix(3) == Data([0xFF, 0xD8, 0xFF]))
    #expect(byID.headers["x-recall-frame-id"] == "\(id)")
    expectSecurityHeaders(byID.headers)
    #expect(byTime.status == 200)
    #expect(byTime.headers["x-recall-frame-id"] == "\(frames[0]["id"] as? Int ?? 0)")
    let playback = try #require(test.queries.mediaFiles).store().playbackFolder
    #expect(playback.path.hasPrefix(test.folder.path))
    func plaintextFiles() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: playback.path)) ?? []
        return names.filter { $0.hasSuffix(".mp4") }
    }
    #expect(plaintextFiles().count == 1)
    await test.queries.frameCache.clear()
    #expect(plaintextFiles().isEmpty)
}

@Test func theFrameEndpointSays404WhenThereIsNoFrame() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let byID = try await test.get("/v1/frame?id=99")
    let byTime = try await test.get("/v1/frame?at=1h")
    let list = try await test.get("/v1/frames")

    #expect(byID.status == 404)
    #expect(byTime.status == 404)
    let text = (byTime.json?["error"] as? [String: Any])?["message"] as? String ?? ""
    #expect(text.contains("visual record may be off"))
    #expect((list.json?["frames"] as? [Any])?.isEmpty == true)
}

@Test func aFrameFarFromTheAskedTimeIsNotShown() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    await test.seedVideo(start: test.now.addingTimeInterval(-7_200))

    let (status, _) = try await test.get("/v1/frame?at=5m")

    #expect(status == 404)
}

@Test func capturedHTMLComesBackAsPlainJSONText() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let script = "<script>alert('xss')</script>"
    let image = #""><img src=x onerror=alert(1)>"#
    try test.database.moments.insert(
        Moment(
            timestamp: test.now.addingTimeInterval(-60),
            appName: #"Evil"><b>App"#,
            bundleID: "com.example.evil",
            windowTitle: image,
            url: "javascript:alert(1)",
            text: "trap \(script) and \(image)",
            source: .accessibility
        )
    )

    let search = try await test.fetch("/v1/search?q=trap", token: test.token)
    let context = try await test.get("/v1/context?at=1m")

    #expect(search.headers["content-type"] == "application/json; charset=utf-8")
    let json = try JSONSerialization.jsonObject(with: search.body) as? [String: Any]
    let result = try #require((json?["results"] as? [[String: Any]])?.first)
    let snippet = result["snippet"] as? String ?? ""
    #expect(snippet.contains(script))
    #expect(snippet.contains(image))
    #expect(result["windowTitle"] as? String == image)
    let moment = context.json?["moment"] as? [String: Any]
    #expect(moment?["text"] as? String == "trap \(script) and \(image)")
    #expect(moment?["app"] as? String == #"Evil"><b>App"#)
}
