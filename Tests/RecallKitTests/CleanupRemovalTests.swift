import Foundation
import RecallCore
import Testing
import os

@testable import RecallKit
@testable import RecallStorage

private struct Rig {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-removal-\(UUID().uuidString)")
    let database: RecallDatabase
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let calls = OSAllocatedUnfairLock(initialState: 0)

    init() throws {
        database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    }

    var media: MediaFolder { MediaFolder(dataDirectory: folder) }

    func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    func file(_ kind: MediaKind, _ start: Date, _ name: String) throws -> String {
        let path = media.newRelativePath(kind: kind, date: start, fileExtension: name)
        let url = try media.url(for: path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(repeating: 7, count: 200_000).write(to: url)
        return path
    }

    func windowCopy(daysAgo days: Double) throws {
        try database.moments.insert(
            Moment(
                timestamp: daysAgo(days),
                appName: "Recall",
                bundleID: OwnApp.bundleID,
                windowTitle: "Search",
                text: "walrus",
                source: .accessibility
            )
        )
    }

    func add(_ kind: Kind, daysAgo days: Double) throws {
        let start = daysAgo(days)
        let end = start.addingTimeInterval(20)
        switch kind {
        case .text:
            try database.moments.insert(
                Moment(
                    timestamp: start,
                    appName: "Notes",
                    bundleID: "test.Notes",
                    windowTitle: "Page",
                    text: "walrus",
                    source: .accessibility
                )
            )
        case .speech:
            try database.transcripts.insert(
                TranscriptRecord(
                    stream: .mic,
                    startedAt: start,
                    endedAt: end,
                    speaker: "me",
                    text: "walrus"
                )
            )
        case .sound:
            try database.audioSegments.insert(
                AudioSegment(
                    stream: .mic,
                    file: file(.audio, start, "m4a"),
                    startedAt: start,
                    endedAt: end,
                    bytes: 200_000
                )
            )
        case .video:
            _ = try database.video.insertSegment(
                VideoSegment(
                    displayID: 1,
                    file: file(.video, start, "mp4"),
                    startedAt: start,
                    endedAt: end,
                    bytes: 200_000,
                    width: 2,
                    height: 2
                )
            )
        }
    }

    func run(budget: Int64? = nil, dryRun: Bool = false) throws -> Int {
        let job = RetentionJob(
            database: database,
            mediaFolder: media,
            policy: RetentionPolicy(
                videoDays: 10,
                audioDays: 10,
                textDays: 10,
                budgetBytes: budget
            ),
            onRemoval: { calls.withLock { $0 += 1 } }
        )
        _ = try job.run(now: now, dryRun: dryRun)
        return calls.withLock { $0 }
    }

    func clean() { try? FileManager.default.removeItem(at: folder) }
}

private enum Kind: CaseIterable, Sendable {
    case text, speech, sound, video
}

@Test func aCleanupThatRemovesNothingSaysNothing() throws {
    let rig = try Rig()
    defer { rig.clean() }
    for kind in Kind.allCases { try rig.add(kind, daysAgo: 2) }
    #expect(try rig.run() == 0)
    #expect(try rig.run(budget: 1_000_000_000_000) == 0)
}

@Test func aDryRunSaysNothing() throws {
    let rig = try Rig()
    defer { rig.clean() }
    for kind in Kind.allCases { try rig.add(kind, daysAgo: 20) }
    #expect(try rig.run(budget: 1, dryRun: true) == 0)
    #expect(try rig.database.moments.count() == 1)
}

@Test(arguments: Kind.allCases)
private func aCleanupThatRemovesOneOldThingSaysSo(kind: Kind) throws {
    let rig = try Rig()
    defer { rig.clean() }
    try rig.add(kind, daysAgo: 20)
    for kind in Kind.allCases { try rig.add(kind, daysAgo: 2) }
    #expect(try rig.run() > 0)
}

@Test func aRemovedCopyOfARecallWindowCounts() throws {
    let rig = try Rig()
    defer { rig.clean() }
    try rig.add(.text, daysAgo: 20)
    try rig.windowCopy(daysAgo: 9)
    try rig.database.database.execute(
        """
        CREATE TEMP TRIGGER stop_text BEFORE DELETE ON moments WHEN old.bundle_id = 'test.Notes'
        BEGIN SELECT RAISE(ABORT, 'fixture abort'); END
        """
    )
    #expect(throws: StorageError.self) { try rig.run() }
    #expect(rig.calls.withLock { $0 } == 1)
    #expect(try rig.database.moments.count() == 1)
}

@Test func theStorageLimitAloneSaysSo() throws {
    let rig = try Rig()
    defer { rig.clean() }
    try rig.add(.video, daysAgo: 2)
    #expect(try rig.run(budget: 1_000_000_000_000) == 0)
    let used = try StorageUsage.measure(
        dataDirectory: rig.folder,
        database: rig.database,
        now: rig.now,
        growth: false
    ).sizes.total
    #expect(try rig.run(budget: used - 100_000) > 0)
    #expect(try rig.database.video.segments(from: .distantPast, to: .distantFuture).isEmpty)
}

@Test func aCleanupThatFailsHalfwayStillSaysWhatWent() throws {
    let rig = try Rig()
    defer { rig.clean() }
    try rig.add(.text, daysAgo: 20)
    try rig.add(.speech, daysAgo: 20)
    try rig.database.database.execute(
        """
        CREATE TEMP TRIGGER stop_speech BEFORE DELETE ON transcript_segments
        BEGIN SELECT RAISE(ABORT, 'fixture abort'); END
        """
    )
    #expect(throws: StorageError.self) { try rig.run() }
    #expect(rig.calls.withLock { $0 } > 0)
    #expect(try rig.database.moments.count() == 0)
}

@Test func theWindowWaitsOnlyWhileSomeoneTypes() {
    func answers(_ steps: [(SearchTyping, TimeInterval)]) -> [Bool] {
        var wait = CleanupWait()
        return steps.map { wait.isOver($0.0, at: $0.1) }
    }
    #expect(answers([(.none, 0)]) == [true])

    let words = (0...50).map { (SearchTyping.text("word \($0)"), 100 + Double($0) * 2) }
    let last = SearchTyping.text("word 50")
    #expect(answers(words).allSatisfy { !$0 })
    #expect(answers(words + [(last, 202.9), (last, 203)]).suffix(2) == [false, true])

    let half = SearchTyping.composing("wa")
    #expect(answers([(half, 0), (half, 59), (half, 60)]) == [false, false, true])
}

private enum Ending: CaseIterable, Sendable {
    case nothingOld, removed, failedHalfway
}

@MainActor @Test(arguments: Ending.allCases)
private func theWindowClosesOnlyWhenSomethingWent(ending: Ending) async throws {
    let rig = try Rig()
    defer { rig.clean() }
    try rig.add(.text, daysAgo: ending == .nothingOld ? 2 : 20)
    try rig.add(.speech, daysAgo: ending == .nothingOld ? 2 : 20)
    if ending == .failedHalfway {
        try rig.database.database.execute(
            """
            CREATE TEMP TRIGGER stop_speech BEFORE DELETE ON transcript_segments
            BEGIN SELECT RAISE(ABORT, 'fixture abort'); END
            """
        )
    }
    let removals = CleanupRemovals()
    let job = RetentionJob(
        database: rig.database,
        mediaFolder: rig.media,
        policy: RetentionPolicy(videoDays: 10, audioDays: 10, textDays: 10),
        onRemoval: removals.note
    )
    var closes = 0
    var failed = false
    do {
        _ = try await removals.closing(
            { closes += 1 },
            after: {
                #expect(closes == 0)
                return try job.run(now: rig.now)
            }
        )
    } catch {
        failed = true
    }
    #expect(failed == (ending == .failedHalfway))
    #expect(closes == (ending == .nothingOld ? 0 : 1))
}
