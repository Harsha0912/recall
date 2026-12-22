import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallServer

@Test func theSearchPageEndpointsNeedTheToken() async throws {
    let paths = [
        "/v1/apps", "/v1/speakers", "/v1/search/modes", "/v1/frames", "/v1/frame?id=1",
        "/v1/frame?id=1&display=1", "/v1/context?at=1h", "/v1/recording",
    ]
    let test = try await TestServer.start()
    defer { test.stop() }

    for path in paths {
        let missing = try await test.send(path)
        let wrong = try await test.send(path, token: String(repeating: "0", count: 64))

        #expect(missing.status == 401, "\(path)")
        #expect(wrong.status == 401, "\(path)")
    }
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

@Test func badSearchPageInputIsA400() async throws {
    let cases = [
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
        ("/v1/frame?id=1&display=main", "display must be"),
        ("/v1/frame?id=1&display=-1", "display must be"),
        ("/v1/frame?id=1&display=4294967296", "display must be"),
        ("/v1/frame?id=1&display=", "display must be"),
        ("/v1/frame?at=1h&display=main", "display must be"),
        ("/v1/frame?at=1h&display=", "display must be"),
    ]
    let test = try await TestServer.start()
    defer { test.stop() }

    for (path, expectedText) in cases {
        let (status, json) = try await test.get(path)

        #expect(status == 400, "\(path)")
        let text = (json?["error"] as? [String: Any])?["message"] as? String ?? ""
        #expect(text.contains(expectedText), "\(path): \(text)")
    }
}

@Test func theFrameEndpointReturnsAPictureOfASeededSegment() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let start = Date(timeIntervalSince1970: test.now.timeIntervalSince1970.rounded(.down) - 1_100)
    let times = await test.seedVideo(start: start)
    try #require(times.count == 4)

    let since = ISO8601DateFormatter().string(from: start.addingTimeInterval(-60))
    let list = try await test.get("/v1/frames?since=\(since)&limit=3")
    let frames = try #require(list.json?["frames"] as? [[String: Any]])
    try #require(frames.count == 3)
    #expect(list.json?["hasMore"] as? Bool == true)
    #expect(frames.first?.keys.sorted() == ["capturedAt", "displayID", "id"])
    let id = try #require(frames[1]["id"] as? Int)

    let playback = try #require(test.queries.mediaFiles).store().playbackFolder
    #expect(playback.path.hasPrefix(test.folder.path))
    func plaintextFiles() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: playback.path)) ?? []
        return names.filter { $0.hasSuffix(".mp4") }
    }

    let display = try #require(frames[1]["displayID"] as? Int)
    let exact = "/v1/frame?id=\(id)&display=\(display)"
    let wrongDisplay = "/v1/frame?id=\(id)&display=\(display + 1)"
    let mismatch = try await test.fetch(wrongDisplay, token: test.token)
    #expect(mismatch.status == 404)
    #expect(mismatch.headers["content-type"] != "image/jpeg")
    #expect(mismatch.headers["x-recall-frame-id"] == nil)
    #expect(mismatch.headers["x-recall-display-id"] == nil)
    #expect(plaintextFiles().isEmpty)

    let formatter = ISO8601DateFormatter()
    let matched = try await test.fetch(exact, token: test.token)
    #expect(matched.status == 200)
    #expect(matched.headers["content-type"] == "image/jpeg")
    #expect(matched.headers["x-recall-frame-id"] == "\(id)")
    #expect(matched.headers["x-recall-display-id"] == "\(display)")
    #expect(matched.headers["x-recall-captured-at"] == formatter.string(from: times[1]))
    expectSecurityHeaders(matched.headers)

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
    #expect(byID.headers["x-recall-display-id"] == "\(display)")
    #expect(byTime.headers["x-recall-display-id"] == "\(display)")
    #expect(byTime.headers["x-recall-captured-at"] == formatter.string(from: times[0]))
    #expect(plaintextFiles().count == 1)
    await test.queries.frameCache.clear()
    #expect(plaintextFiles().isEmpty)
}

@Test func nearestFrameHonorsTheRequestedDisplay() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let start = Date(timeIntervalSince1970: test.now.timeIntervalSince1970.rounded(.down) - 1_100)
    let later = start.addingTimeInterval(30)
    await test.seedVideo(start: start, displayID: 1)
    await test.seedVideo(start: later, displayID: 2)
    let formatter = ISO8601DateFormatter()
    let path = "/v1/frame?at=\(formatter.string(from: start))"
    let closest = try await test.fetch(path, token: test.token)
    let selected = try await test.fetch(path + "&display=2", token: test.token)
    let absent = try await test.fetch(path + "&display=3", token: test.token)

    #expect(closest.status == 200)
    #expect(closest.headers["x-recall-display-id"] == "1")
    #expect(closest.headers["x-recall-captured-at"] == formatter.string(from: start))
    #expect(selected.status == 200)
    #expect(selected.headers["content-type"] == "image/jpeg")
    #expect(selected.headers["x-recall-display-id"] == "2")
    #expect(selected.headers["x-recall-captured-at"] == formatter.string(from: later))
    #expect(absent.status == 404)
    #expect(absent.headers["x-recall-display-id"] == nil)
    await test.queries.frameCache.clear()
}

@Test func aFrameLinkedToAnotherDisplayIsRejectedBeforeDecryption() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let start = test.now.addingTimeInterval(-1_100)
    await test.seedVideo(start: start)
    let original = try test.database.video.frame(nearest: start, displayID: 1)
    var frame = try #require(original)
    frame.id = nil
    frame.displayID = 2
    let saved = try test.database.video.insertFrame(frame)
    let id = try #require(saved.id)
    let at = ISO8601DateFormatter().string(from: start)
    let exact = "/v1/frame?id=\(id)"
    for path in [exact, exact + "&display=2", "/v1/frame?at=\(at)&display=2"] {
        let response = try await test.fetch(path, token: test.token)
        #expect(response.status == 404)
        #expect(response.headers["content-type"] != "image/jpeg")
        #expect(response.headers["x-recall-display-id"] == nil)
    }
    let playback = try #require(test.queries.mediaFiles).store().playbackFolder
    if FileManager.default.fileExists(atPath: playback.path) {
        let files = try FileManager.default.contentsOfDirectory(atPath: playback.path)
        #expect(!files.contains { $0.hasSuffix(".mp4") })
    }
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
