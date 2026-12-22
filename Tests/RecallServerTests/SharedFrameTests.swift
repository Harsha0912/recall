import Foundation
import RecallCore
import RecallKit
import RecallScreen
import RecallStorage
import Testing

@testable import RecallServer

private final class ScriptedScreen: ScreenSnapshotProvider {
    var current: ScreenSnapshot?

    func snapshot() -> ScreenSnapshot? { current }
}

private func notes(_ time: Date, _ text: String = "tulips and roses") -> ScreenSnapshot {
    ScreenSnapshot(
        appName: "Notes",
        bundleID: "com.apple.Notes",
        windowTitle: "Garden",
        text: text,
        capturedAt: time
    )
}

private func vault(_ time: Date, title: String = "Vault keys", text: String = "ledger")
    -> ScreenSnapshot
{
    ScreenSnapshot(
        appName: "Vault",
        bundleID: "com.example.Vault",
        windowTitle: title,
        text: text,
        capturedAt: time
    )
}

private enum ReadTiming: CaseIterable {
    case spaced, partial, joined

    func reads(from start: Date) -> [ScreenSnapshot] {
        switch self {
        case .spaced: [notes(start - 60), notes(start - 1), vault(start + 9)]
        case .partial: [notes(start - 60), vault(start + 1, title: "", text: "")]
        case .joined: [notes(start - 3), notes(start + 9, "tulips and roses\nlilies")]
        }
    }
}

private func frameIDs(_ json: [String: Any]?) throws -> [Int64] {
    let frames = try #require(json?["frames"] as? [[String: Any]])
    return frames.compactMap { ($0["id"] as? NSNumber)?.int64Value }
}

private func pageToken(_ test: TestServer) async throws -> String {
    let fragment = try #require(try test.server.searchPageURL()?.fragment)
    let ticket = String(fragment.dropFirst("ticket=".count))
    let body = try JSONSerialization.data(withJSONObject: ["ticket": ticket])
    let (_, json) = try await test.send("/v1/ui/session", method: "POST", body: body)
    return try #require(json?["token"] as? String)
}

private func capture(_ reads: [ScreenSnapshot], into test: TestServer) throws {
    let screen = ScriptedScreen()
    let pipeline = CapturePipeline(
        provider: screen,
        store: test.database.moments,
        exclusions: .defaults
    )
    for read in reads {
        screen.current = read
        try pipeline.captureOnce()
    }
}

private func write(_ settings: String, to test: TestServer) throws {
    let file = test.folder.appendingPathComponent(UserSettings.fileName)
    try Data(settings.utf8).write(to: file, options: .atomic)
}

@Test(arguments: ReadTiming.allCases)
private func sharedFramesFollowTheReadsAroundThem(_ timing: ReadTiming)
    async throws
{
    let test = try await TestServer.start()
    defer { test.stop() }
    let start = test.now.addingTimeInterval(-400)
    try capture(timing.reads(from: start), into: test)
    try #require(await test.seedVideo(start: start).count == 4)
    let page = try await pageToken(test)
    let allowed = try frameIDs(try await test.get("/v1/frames").json)
    try #require(allowed.count == 4)
    let at = ISO8601DateFormatter().string(from: start + 2)
    let nearest = "/v1/frame?at=\(at)"
    try #require(try await test.fetch(nearest, token: test.token).status == 200)

    try write(#"{"claudeHiddenBundleIDs":["com.example.Vault"]}"#, to: test)

    #expect(try frameIDs(try await test.get("/v1/frames").json).isEmpty)
    let nearestStatus = try await test.fetch(nearest, token: test.token).status
    #expect(nearestStatus == 404)
    for id in allowed {
        let shared = try await test.fetch("/v1/frame?id=\(id)", token: test.token)
        #expect(shared.status == 404)
        let own = try await test.fetch("/v1/frame?id=\(id)", token: page)
        #expect(own.status == 200)
        #expect(own.headers["content-type"] == "image/jpeg")
    }

    try write("{}", to: test)
    #expect(try frameIDs(try await test.get("/v1/frames").json) == allowed)
    await test.queries.frameCache.clear()
}

@Test func framesRightAfterAReadAreShared() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let start = test.now.addingTimeInterval(-400)
    try capture([notes(start), notes(start + 4, "tulips and roses\nlilies")], into: test)
    try #require(await test.seedVideo(start: start).count == 4)
    try write(#"{"claudeHiddenBundleIDs":["com.example.Vault"]}"#, to: test)

    let ids = try frameIDs(try await test.get("/v1/frames").json)

    #expect(ids.count == 4)
    let image = try await test.fetch("/v1/frame?id=\(try #require(ids.first))", token: test.token)
    #expect(image.status == 200)
    await test.queries.frameCache.clear()
}
