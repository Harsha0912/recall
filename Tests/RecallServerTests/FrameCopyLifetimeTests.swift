import Foundation
import RecallKit
import RecallStorage
import Testing

@testable import RecallServer

@Test func aFrameAskedForJustBeforeADeleteLeavesNoCopy() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let start = test.now - 100
    let times = await test.seedVideo(start: start)
    #expect(times.count == 4)
    let frame = try #require(
        try test.database.video.frames(from: start - 1, to: start + 20).first?.id
    )
    let playback = test.folder.appendingPathComponent("playback")
    func copies() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: playback.path)) ?? []
    }
    #expect(try await test.fetch("/v1/frame?id=\(frame)", token: test.token).status == 200)
    #expect(copies().count == 1)
    await test.server.clearFrameCache()
    #expect(copies().isEmpty)
    #expect(try await test.fetch("/v1/frame?id=\(frame)", token: test.token).status == 200)
    #expect(copies().count == 1)

    let deleter = RecentDeleter(
        database: test.database,
        mediaFolder: MediaFolder(dataDirectory: test.folder)
    )
    let report = try deleter.delete(from: start - 1, to: .distantFuture)

    #expect(report.records.videoSegments.count == 1)
    let deadline = ContinuousClock.now + .seconds(10)
    while !copies().isEmpty, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(copies().isEmpty)
    #expect(try await test.fetch("/v1/frame?id=\(frame)", token: test.token).status == 404)
    #expect(copies().isEmpty)
}
