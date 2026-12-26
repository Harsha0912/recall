import Darwin
import Foundation
import Testing
import os

@testable import RecallKit

private final class Watched: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (uptime: 0.0, until: 0.0))

    init(until: TimeInterval) { state.withLock { $0.until = until } }

    var uptime: TimeInterval { state.withLock { $0.uptime } }

    var watch: UpdateWatch {
        UpdateWatch(
            watching: { self.state.withLock { $0.uptime < $0.until } },
            uptime: { self.uptime },
            pause: { self.state.withLock { $0.uptime += 1 } }
        )
    }
}

@Suite struct UpdateWatchTests {
    private func holding(in data: URL, _ body: () throws -> Void) throws {
        let path = data.appendingPathComponent("update-guard.lock").path
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        try body()
    }

    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-watch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        return root
    }

    @Test func theLockOfAnOlderGuardIsSeenByItsName() throws {
        let data = try folder()
        defer { try? FileManager.default.removeItem(at: data) }
        let watch = UpdateWatch(dataDirectory: data)

        #expect(!watch.isOn)
        try holding(in: data) { #expect(watch.isOn) }
        #expect(!watch.isOn)
    }

    @Test func theAppThatIsBeingReplacedDoesNotWaitForItsOwnGuard() throws {
        let data = try folder()
        defer { try? FileManager.default.removeItem(at: data) }
        let app = data.appendingPathComponent("Recall.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleVersion": "1.0.1", "RecallSchemaVersion": 10],
            format: .xml,
            options: 0
        ).write(to: contents.appendingPathComponent("Info.plist"))
        let store = UpdateWayBack(
            dataDirectory: data,
            seal: { _ in Data([1]) },
            clone: { try FileManager.default.copyItem(at: $0, to: $1) }
        )
        let watch = UpdateWatch(dataDirectory: data)
        _ = try store.prepare(bundle: app, owner: getpid(), hadLibrary: true, now: Date())
        let own = try store.record()
        #expect(own.ownerStart != nil)
        try holding(in: data) { #expect(!watch.isOn) }

        let earlier = UpdateWayBack.Record(
            app: own.app,
            version: own.version,
            schema: own.schema,
            code: own.code,
            owner: own.owner,
            ownerStart: .distantPast,
            hadLibrary: own.hadLibrary,
            savedAt: own.savedAt,
            settings: own.settings
        )
        try JSONEncoder().encode(earlier)
            .write(to: store.folder.appendingPathComponent(UpdateWayBack.recordName))
        chmod(store.folder.appendingPathComponent(UpdateWayBack.recordName).path, 0o600)
        #expect(try store.record() == earlier)
        try holding(in: data) { #expect(watch.isOn) }
    }

    @Test func theWaitEndsWithTheGuard() async {
        let watched = Watched(until: 31)
        await watched.watch.end { true }
        #expect(watched.uptime == 31)
    }

    @Test func aGuardThatNeverEndsDoesNotKeepTheLinkOffForever() async {
        let watched = Watched(until: .infinity)
        await watched.watch.end { true }
        #expect(watched.uptime == 2_100)
    }

    @Test func theWaitEndsWhenNobodyWantsTheLinkAnyMore() async {
        let watched = Watched(until: .infinity)
        await watched.watch.end { watched.uptime < 5 }
        #expect(watched.uptime == 5)
    }
}
