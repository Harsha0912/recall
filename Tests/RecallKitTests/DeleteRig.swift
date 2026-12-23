import Foundation
import RecallCore
import RecallScreen
import RecallTestSupport
import Testing

@testable import RecallKit
@testable import RecallStorage

final class ScriptedScreen: ScreenSnapshotProvider {
    var current: ScreenSnapshot?
    var time = DeleteRig.now
    var isRecallInFront = false
    var whileReading = {}

    func snapshot() -> ScreenSnapshot? {
        whileReading()
        return current
    }
}

final class DeleteRig {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let readEvery: TimeInterval = 10

    struct Deleter {
        let rig: DeleteRig

        @discardableResult
        func deleteLast(minutes: Int, now: Date) throws -> DeletionReport {
            try rig.keepReading(until: now)
            return try rig.appDeleter.deleteLast(minutes: minutes, now: now)
        }
    }

    let folder = temporaryFolder()
    let keys = InMemoryKeyStore()
    let screen = ScriptedScreen()
    private(set) var database: RecallDatabase
    private(set) var pipeline: CapturePipeline
    var isReading = true
    private let shortestUpdateGap: TimeInterval

    init(shortestUpdateGap: TimeInterval = 0) throws {
        self.shortestUpdateGap = shortestUpdateGap
        database = try RecallDatabase.open(in: folder, keyStore: keys)
        pipeline = Self.pipeline(screen, database, shortestUpdateGap)
    }

    private static func pipeline(
        _ screen: ScriptedScreen,
        _ database: RecallDatabase,
        _ gap: TimeInterval
    ) -> CapturePipeline {
        CapturePipeline(
            provider: screen,
            store: database.moments,
            exclusions: ExclusionList(
                bundleIDs: ["test.Vault"],
                hosts: [],
                privateWindowMarkers: []
            ),
            shortestUpdateGap: gap,
            clock: { screen.current?.capturedAt ?? screen.time }
        )
    }

    var appDeleter: RecentDeleter {
        RecentDeleter(database: database, mediaFolder: MediaFolder(dataDirectory: folder))
    }

    var deleter: Deleter { Deleter(rig: self) }

    func keepReading(until end: Date) throws {
        guard isReading, var snapshot = screen.current else { return }
        var time = snapshot.capturedAt + Self.readEvery
        while time < end {
            snapshot.capturedAt = time
            screen.current = snapshot
            _ = try pipeline.captureOnce()
            time += Self.readEvery
        }
    }

    @discardableResult
    func show(
        _ text: String,
        title: String = "Diary",
        app: String = "Notes",
        url: String? = nil,
        newestPart: Bool = false,
        at offset: TimeInterval
    ) throws
        -> CaptureOutcome
    {
        try keepReading(until: Self.now + offset)
        isReading = true
        screen.current = ScreenSnapshot(
            appName: app,
            bundleID: "test.\(app)",
            windowTitle: title,
            url: url,
            text: text,
            capturedAt: Self.now + offset
        )
        screen.current?.isNewestPart = newestPart
        return try pipeline.captureOnce()
    }

    func leave(_ text: String, title: String = "Diary", from first: Int, through last: Int) throws {
        for offset in stride(from: first, through: last, by: 10) {
            try show(text, title: title, at: Double(offset))
        }
    }

    func pause(at offset: TimeInterval) throws {
        try keepReading(until: Self.now + offset)
        screen.current?.capturedAt = Self.now + offset
        pipeline.stopLooking()
        isReading = false
    }

    func readNothing(from first: Double, through last: Double) throws {
        try keepReading(until: Self.now + first)
        screen.current = nil
        for offset in stride(from: first, through: last, by: Self.readEvery) {
            screen.time = Self.now + offset
            #expect(try pipeline.captureOnce() == .nothingOnScreen)
        }
    }

    func restart(at offset: TimeInterval) throws {
        try pause(at: offset)
        database = try secondConnection()
        pipeline = Self.pipeline(screen, database, shortestUpdateGap)
    }

    func secondConnection() throws -> RecallDatabase {
        try RecallDatabase(
            databaseURL: folder.appendingPathComponent(RecallDatabase.fileName),
            keyStore: keys
        )
    }

    @discardableResult
    func deleteFromTheCommand(minutes: Int = 15, now: Date = now) throws -> DeletionReport {
        try RecentDeleter(
            database: try secondConnection(),
            mediaFolder: MediaFolder(dataDirectory: folder)
        ).deleteLast(minutes: minutes, now: now)
    }

    func expectOnlyTheOpenPageGoes(sourceLocation: SourceLocation = #_sourceLocation) throws {
        let before = try texts()
        let report = try deleter.deleteLast(minutes: 15, now: Self.now)
        #expect(report.records.moments == 1, sourceLocation: sourceLocation)
        #expect(try texts() == before.dropLast(), sourceLocation: sourceLocation)
    }

    func texts() throws -> [String] {
        try database.moments.moments(from: .distantPast, to: .distantFuture).map(\.text)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: folder) }
}
