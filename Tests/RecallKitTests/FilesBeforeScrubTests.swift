import Foundation
import RecallCore
import RecallProcessTestSupport
import Testing
import os

@testable import RecallKit
@testable import RecallStorage

private struct Rig {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-files-before-scrub-\(UUID().uuidString)")
    let database: RecallDatabase
    let media: MediaFolder
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let store: EncryptedFileStore

    init() throws {
        database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        media = MediaFolder(dataDirectory: folder)
        store = try EncryptedFileStore(
            dataDirectory: folder,
            key: DatabaseKey.random(),
            playbackFolder: folder.appendingPathComponent("playback")
        )
        try GoogleDriveSwitch.set(true, in: folder)
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }

    @discardableResult
    func text(hoursAgo: Double, app: String = "com.apple.Notes", words: Int = 1) throws -> UUID {
        let moment = Moment(
            timestamp: now.addingTimeInterval(-hoursAgo * 3_600),
            appName: app == OwnApp.bundleID ? "Recall" : "Notes",
            bundleID: app,
            windowTitle: "generated",
            text: (0..<words).map { "word\($0 * 7_919 % 90_000)" }.joined(separator: " "),
            source: .accessibility
        )
        try database.moments.insert(moment)
        return moment.id
    }

    func windowCopies(hoursAgo: Double) throws -> [String] {
        try (0..<30).map { index in
            let hours = hoursAgo + Double(index) / 60
            let start = now.addingTimeInterval(-hours * 3_600)
            let copy = try text(hoursAgo: hours, app: OwnApp.bundleID)
            let file = try store.write(
                Data(repeating: 1, count: 500),
                kind: .video,
                startedAt: start,
                fileExtension: "mp4"
            )
            _ = try database.insertVideo(
                VideoSegment(
                    displayID: 1,
                    file: file,
                    startedAt: start,
                    endedAt: start.addingTimeInterval(5),
                    bytes: 500,
                    width: 2,
                    height: 2
                ),
                frames: [PendingFrame(capturedAt: start, offsetMilliseconds: 0)],
                showing: [copy]
            )
            return file
        }
    }

    func expectFilesGone<Report: Sendable>(
        _ files: [String],
        beforeTheScrubOf run: @escaping @Sendable () throws -> Report
    ) throws -> Report {
        let paths = files.map { folder.appendingPathComponent($0).path }
        func present(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
        #expect(paths.allSatisfy(present))
        let ended = OSAllocatedUnfairLock<Result<Report, any Error>?>(initialState: nil)
        let done = DispatchSemaphore(value: 0)
        try ProcessLock.purge.held(in: folder) {
            Thread.detachNewThread {
                let result = Result { try run() }
                ended.withLock { $0 = result }
                done.signal()
            }
            let deadline = Date().addingTimeInterval(TimeInterval(longestWait))
            while paths.allSatisfy(present), Date() < deadline { usleep(200) }
            try #require(!paths.allSatisfy(present), "no file was removed")
            let queued = try DriveForgetList.loadPending(in: folder)
            #expect(Set(queued) == Set(files))
            try waitOnThisThread("the files to go") { !paths.contains(where: present) }
            #expect(ended.withLock { $0 == nil })
            #expect(database.hasPendingPurge)
        }
        #expect(done.wait(timeout: .now() + .seconds(longestWait)) == .success)
        #expect(!database.hasPendingPurge)
        return try #require(ended.withLock { $0 }).get()
    }
}

@Test func aDeleteRemovesItsFilesBeforeItScrubsTheDatabase() throws {
    let rig = try Rig()
    defer { rig.remove() }
    let files = try rig.windowCopies(hoursAgo: 1)
    let deleter = RecentDeleter(
        database: rig.database,
        mediaFolder: rig.media,
        playbackFolder: rig.folder.appendingPathComponent("playback")
    )
    let start = rig.now.addingTimeInterval(-7_200)

    let report = try rig.expectFilesGone(files) {
        try deleter.delete(from: start, to: .distantFuture)
    }

    #expect(report.records.purged && report.filesDeleted == files.count && !report.hasFailures)
}

@Test func aCleanupRemovesItsFilesBeforeItScrubsTheDatabase() throws {
    let rig = try Rig()
    defer { rig.remove() }
    try rig.text(hoursAgo: 100 * 24)
    let files = try rig.windowCopies(hoursAgo: 5 * 24)
    let job = RetentionJob(
        database: rig.database,
        mediaFolder: rig.media,
        policy: RetentionPolicy(videoDays: 8, audioDays: 30, textDays: 90)
    )
    let now = rig.now

    let report = try rig.expectFilesGone(files) { try job.run(now: now) }

    #expect(report.textRecords == 1 && report.filesDeleted == files.count)
    #expect(report.fileErrors.isEmpty)
}

@Test func theStorageLimitRemovesItsFilesBeforeItScrubsTheDatabase() throws {
    let rig = try Rig()
    defer { rig.remove() }
    for index in 0..<60 { try rig.text(hoursAgo: 48 + Double(index), words: 1_500) }
    let files = try rig.windowCopies(hoursAgo: 1)
    _ = try rig.database.purgeDeletedContent()
    let sizes = try StorageUsage.measure(
        dataDirectory: rig.folder,
        database: rig.database,
        now: rig.now,
        growth: false
    ).sizes
    let limit = StorageBudget(
        database: rig.database,
        mediaFolder: rig.media,
        budget: sizes.total - sizes.text / 4,
        deletesOldText: true
    )
    let now = rig.now

    let report = try rig.expectFilesGone(files) { limit.enforce(now: now) }

    #expect(report.textRecords > files.count && report.videoSegments.count == files.count)
    #expect(report.errors.isEmpty)
}
