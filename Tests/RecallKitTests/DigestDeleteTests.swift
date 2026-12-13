import Darwin
import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallKit

@Test func unreadableExportSettingsWarnWithoutBlockingDeletionAndRetryAfterRepair() throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-10"
    let config = ConfigFile.url(in: fixture.folder)
    let settings = try Data(contentsOf: config)
    let plain = try #require(fixture.digests.plainURL(day: day))
    try fixture.digests.write("# Digest", day: day)
    try fixture.addMoment(day, hour: 11)
    let now = DigestFixture.date(day, hour: 12)
    let deleter = fixture.deleter
    try Data("{".utf8).write(to: config)

    let report = try deleter.deleteLast(minutes: 90, now: now)

    #expect(report.records.moments == 1)
    #expect(report.digestsDeleted == [day])
    #expect(!fixture.digests.exists(day: day))
    #expect(FileManager.default.fileExists(atPath: plain.path))
    #expect(report.fileErrors.contains { $0.contains("config.json") && $0.contains("plain text") })

    try settings.write(to: config)
    let retry = try deleter.deleteLast(minutes: 90, now: now.addingTimeInterval(86400))
    #expect(retry.fileErrors.isEmpty)
    #expect(retry.plainDigestsDeleted == [day])
    #expect(!FileManager.default.fileExists(atPath: plain.path))
}

@Test func deletingARangeDeletesTheSealedAndPlainDigestOfEveryDayItTouches() throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    for day in ["2026-12-09", "2026-12-10", "2026-12-11", "2026-12-12"] {
        try fixture.digests.write("# Digest for \(day)", day: day)
    }
    try fixture.addMoment("2026-12-10", hour: 23)

    let report = try fixture.deleter.delete(
        from: DigestFixture.date("2026-12-10", hour: 23, minute: 30),
        to: DigestFixture.date("2026-12-11", hour: 1),
        now: DigestFixture.date("2026-12-12", hour: 12)
    )

    #expect(report.digestsDeleted == ["2026-12-10", "2026-12-11"])
    #expect(report.plainDigestsDeleted == ["2026-12-10", "2026-12-11"])
    #expect(fixture.digests.days() == ["2026-12-09", "2026-12-12"])
    let plain = try FileManager.default.contentsOfDirectory(atPath: fixture.plainFolder!.path)
    #expect(plain.sorted() == ["2026-12-09.md", "2026-12-12.md"])
    #expect(report.summary.contains("Also deleted the digests for 2026-12-10, 2026-12-11."))
    #expect(
        report.summary.contains(
            "Also deleted the plain text copy of the digest for 2026-12-10, 2026-12-11."
        )
    )
    #expect(
        report.summary.contains("will not write a digest on its own for 2026-12-10, 2026-12-11.")
    )
    let state = try DigestStateFile.read(in: fixture.folder)
    #expect(state.skipped == ["2026-12-10": .deleted, "2026-12-11": .deleted])
}

@Test func aRangeThatEndsAtMidnightLeavesTheNextDayAlone() throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.digests.write("# a", day: "2026-12-10")
    try fixture.digests.write("# b", day: "2026-12-11")

    let report = try fixture.deleter.delete(
        from: DigestFixture.date("2026-12-10", hour: 22),
        to: DigestFixture.date("2026-12-11", hour: 0),
        now: DigestFixture.date("2026-12-12", hour: 12)
    )

    #expect(report.digestsDeleted == ["2026-12-10"])
    #expect(fixture.digests.days() == ["2026-12-11"])
    #expect(try DigestStateFile.read(in: fixture.folder).skipped == ["2026-12-10": .deleted])
}

@Test func deletingTheLastMinutesMarksTodaySoItIsNeverWrittenByItself() throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.digests.write("# Digest", day: "2026-12-10")
    let now = DigestFixture.date("2026-12-12", hour: 12)

    let report = try fixture.deleter.deleteLast(minutes: 15, now: now)

    #expect(report.digestsDeleted.isEmpty)
    #expect(report.daysWithoutDigest == ["2026-12-12"])
    #expect(report.summary.hasSuffix("Recall will not write a digest on its own for 2026-12-12."))
    let state = try DigestStateFile.read(in: fixture.folder)
    #expect(state.skipped == ["2026-12-12": .deleted])
    let due = DigestSchedule(hour: 3, calendar: digestCalendar)
        .dueDays(now: DigestFixture.date("2026-12-13", hour: 4), written: [], state: state)
    #expect(!due.contains("2026-12-12"))
}

@Test func withoutDigestsADeleteSaysNothingAboutThem() throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }

    let report = try fixture.deleter.deleteLast(
        minutes: 60,
        now: DigestFixture.date("2026-12-12", hour: 12)
    )

    #expect(!report.summary.contains("digest"))
}

@Test func aDigestThatCannotBeRemovedIsReportedAndTheRestStillGo() throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.digests.write("# a", day: "2026-12-10")
    try fixture.digests.write("# b", day: "2026-12-11")
    let stuck = fixture.digests.fileURL(day: "2026-12-10")
    try FileManager.default.removeItem(at: stuck)
    try FileManager.default.createDirectory(
        at: stuck.appendingPathComponent("inside"),
        withIntermediateDirectories: true
    )
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: stuck.path)
    defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stuck.path)
    }

    let removal = fixture.digests.delete(
        overlapping: DigestFixture.date("2026-12-10", hour: 0),
        to: DigestFixture.date("2026-12-12", hour: 0)
    )

    #expect(removal.sealed == ["2026-12-11"])
    #expect(removal.failures.count == 1)
    #expect(removal.failures.first?.contains("2026-12-10.md.enc") == true)
}

@Test func leftoverPartialFilesAreRemovedOnDelete() throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.digests.write("# a", day: "2026-12-10")
    let partial = fixture.digests.url.appendingPathComponent(
        ".recall-digest.2026-12-11.\(UUID()).partial"
    )
    try Data("half a digest".utf8).write(to: partial)

    _ = fixture.digests.delete(overlapping: .distantPast, to: .distantPast)

    #expect(!FileManager.default.fileExists(atPath: partial.path))
    #expect(fixture.digests.days() == ["2026-12-10"])
}

@Test func deletingDigestsLeavesUnrelatedPlainFilesAndNonregularTargetsAlone() throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    try fixture.digests.write("owned", day: "2026-12-08")
    let folder = try #require(fixture.plainFolder)
    let unrelated = folder.appendingPathComponent("2026-12-09.md")
    try Data("my notes".utf8).write(to: unrelated)
    let directory = folder.appendingPathComponent("2026-12-10.md")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let inside = directory.appendingPathComponent("keep")
    try Data("inside".utf8).write(to: inside)
    let link = folder.appendingPathComponent("2026-12-11.md")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: unrelated)

    let removal = fixture.digests.delete(
        overlapping: DigestFixture.date("2026-12-08", hour: 0),
        to: DigestFixture.date("2026-12-12", hour: 0)
    )

    #expect(removal.plain == ["2026-12-08"])
    #expect(try String(contentsOf: unrelated, encoding: .utf8) == "my notes")
    #expect(try String(contentsOf: inside, encoding: .utf8) == "inside")
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == unrelated.path)
}

@Test func partialCleanupRemovesOnlyOwnedPlainPartialsAndNeverDirectories() throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    try fixture.digests.write("owned", day: "2026-12-08")
    let folder = try #require(fixture.plainFolder)
    let owned = folder.appendingPathComponent(".recall-digest.2026-12-08.\(UUID()).partial")
    try FileManager.default.moveItem(
        at: try #require(fixture.digests.plainURL(day: "2026-12-08")),
        to: owned
    )
    let unrelated = folder.appendingPathComponent(".notes.partial")
    try Data("my notes".utf8).write(to: unrelated)
    let unowned = folder.appendingPathComponent(".recall-digest.2026-12-09.\(UUID()).partial")
    try Data("not an export".utf8).write(to: unowned)
    let directory = fixture.digests.url.appendingPathComponent(
        ".recall-digest.2026-12-10.\(UUID()).partial"
    )
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let inside = directory.appendingPathComponent("keep")
    try Data("inside".utf8).write(to: inside)
    let link = folder.appendingPathComponent(".recall-digest.2026-12-11.\(UUID()).partial")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: unrelated)

    fixture.digests.removeLeftovers()

    #expect(!FileManager.default.fileExists(atPath: owned.path))
    #expect(try String(contentsOf: unrelated, encoding: .utf8) == "my notes")
    #expect(try String(contentsOf: unowned, encoding: .utf8) == "not an export")
    #expect(try String(contentsOf: inside, encoding: .utf8) == "inside")
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == unrelated.path)
}

@Test(arguments: [true, false])
func deletingEitherSideOfMidnightInvalidatesBothDaysOfASpanningTranscript(
    deleteBeforeMidnight: Bool
) async throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let midnight = DigestFixture.date("2026-12-11", hour: 0)
    let days = ["2026-12-10", "2026-12-11"]
    let otherDay = deleteBeforeMidnight ? days[1] : days[0]
    let now = DigestFixture.date("2026-12-12", hour: 12)
    for day in days + ["2026-12-09", "2026-12-12"] {
        try fixture.digests.write("existing digest", day: day)
    }
    try fixture.database.transcripts.insert(
        TranscriptRecord(
            stream: .mic,
            startedAt: midnight.addingTimeInterval(-2),
            endedAt: midnight.addingTimeInterval(5),
            speaker: "Sam",
            text: "Review the layout."
        )
    )
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer])
    await generator.setBlocks()
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )
    let run = Task {
        try await writer.write(day: otherDay, force: true, byHand: true, now: now)
    }
    await generator.waitForCall()
    let report = try fixture.deleter.delete(
        from: deleteBeforeMidnight ? midnight.addingTimeInterval(-60) : midnight,
        to: deleteBeforeMidnight ? midnight : midnight.addingTimeInterval(60),
        now: now
    )
    await generator.release()
    await #expect(throws: DigestFailure.deletedMeanwhile(otherDay)) { try await run.value }
    #expect(report.records.transcriptSegments == 1)
    #expect(report.digestsDeleted == days)
    #expect(report.plainDigestsDeleted == days)
    #expect(fixture.digests.days() == ["2026-12-09", "2026-12-12"])
    let state = try DigestStateFile.read(in: fixture.folder)
    #expect(state.skipped == ["2026-12-10": .deleted, "2026-12-11": .deleted])
}

@Test func aMomentUpdatedExactlyAtMidnightInvalidatesBothDays() throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    let midnight = DigestFixture.date("2026-12-11", hour: 0)
    try fixture.database.moments.insert(
        Moment(
            timestamp: midnight.addingTimeInterval(-5),
            appName: "Notes",
            bundleID: "com.example.notes",
            windowTitle: "Fair plan",
            text: "Review the layout.",
            source: .accessibility,
            updatedAt: midnight
        )
    )
    let report = try fixture.deleter.delete(
        from: midnight.addingTimeInterval(-60),
        to: midnight,
        now: midnight.addingTimeInterval(60)
    )
    #expect(report.records.moments == 1)
    let state = try DigestStateFile.read(in: fixture.folder)
    #expect(state.skipped == ["2026-12-10": .deleted, "2026-12-11": .deleted])
}

@Test(arguments: [true, false])
func aPlainExportReassignedToAnotherDayIsPreserved(copy: Bool) throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let digests = fixture.digests
    let first = "2026-12-07"
    let second = "2026-12-08"
    try digests.write("original", day: first)
    let original = try #require(digests.plainURL(day: first))
    let other = try #require(digests.plainURL(day: second))
    if copy {
        try FileManager.default.copyItem(at: original, to: other)
    } else {
        try FileManager.default.moveItem(at: original, to: other)
    }
    #expect(throws: CocoaError.self) { try digests.write("replacement", day: second) }
    #expect(try digests.read(day: second) == nil)
    let result = digests.delete(
        overlapping: DigestFixture.date(second, hour: 0),
        to: DigestFixture.date(second, hour: 1)
    )
    #expect(result.plain.isEmpty)
    #expect(result.failures.first?.contains("Plain text may remain") == true)
    #expect(try String(contentsOf: other, encoding: .utf8) == "original")
}

@Test(arguments: [true, false])
func editedOrUnmarkedExportsSurviveReplacementAndWarnOnDelete(stripMetadata: Bool) throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let digests = fixture.digests
    let day = "2026-12-08"
    try digests.write("first", day: day)
    try digests.write("draft", day: day)
    let plain = try #require(digests.plainURL(day: day))
    if stripMetadata {
        #expect(removexattr(plain.path, "org.recall.digest-export", XATTR_NOFOLLOW) == 0)
    } else {
        let handle = try FileHandle(forWritingTo: plain)
        try handle.write(contentsOf: Data("notes".utf8))
        try handle.close()
    }
    #expect(throws: CocoaError.self) { try digests.write("replacement", day: day) }
    #expect(try digests.read(day: day) == "draft")
    let report = try fixture.deleter.delete(
        from: DigestFixture.date(day, hour: 0),
        to: DigestFixture.date(day, hour: 1),
        now: DigestFixture.date(day, hour: 2)
    )
    #expect(report.digestsDeleted == [day])
    #expect(report.plainDigestsDeleted.isEmpty)
    #expect(
        report.fileErrors.contains {
            $0.contains(plain.lastPathComponent) && $0.contains("Plain text may remain")
        }
    )
    #expect(try String(contentsOf: plain, encoding: .utf8) == (stripMetadata ? "draft" : "notes"))
}

@Test(arguments: ["2026-12-10", "2026-11-01", "2026-03-08"])
func deletionAfterTravelUsesTheOriginalLocalMidnight(day: String) throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    var chicago = digestCalendar
    chicago.timeZone = try #require(TimeZone(identifier: "America/Chicago"))
    let digests = DigestFolder(
        dataDirectory: fixture.folder,
        calendar: chicago,
        files: fixture.files,
        plainFolder: fixture.plainFolder
    )
    let next = ["2026-12-10": "2026-12-11", "2026-11-01": "2026-11-02", "2026-03-08": "2026-03-09"]
    let following = try #require(next[day])
    let midnight = DigestFixture.date(following, hour: day == "2026-03-08" ? 5 : 6)
    try fixture.digests.write("old interval", day: day)
    try digests.write("first", day: day)
    try digests.write("second", day: following)

    let report = try fixture.deleter.delete(
        from: midnight.addingTimeInterval(-60),
        to: midnight,
        now: midnight
    )

    #expect(report.fileErrors.isEmpty)
    #expect(report.digestsDeleted == [day])
    #expect(report.plainDigestsDeleted == [day])
    #expect(digests.days() == [following])
    let nextPlain = try #require(digests.plainURL(day: following))
    #expect(try String(contentsOf: nextPlain, encoding: .utf8) == "second")
}

@Test(arguments: [false, true])
func incompleteIntervalMetadataWarnsAndLeavesOnlyTheUncertainCopy(plain: Bool) throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-10"
    try fixture.digests.write("first", day: day)
    let sealed = fixture.digests.fileURL(day: day)
    let export = try #require(fixture.digests.plainURL(day: day))
    let uncertain = plain ? export : sealed
    let attribute = "org.recall.digest-interval"
    if plain {
        #expect(removexattr(uncertain.path, attribute, XATTR_NOFOLLOW) == 0)
    } else {
        let result = Data("bad".utf8).withUnsafeBytes {
            setxattr(uncertain.path, attribute, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        #expect(result == 0)
    }
    var east = digestCalendar
    east.timeZone = try #require(TimeZone(secondsFromGMT: 6 * 3600))
    let deleter = RecentDeleter(
        database: fixture.database,
        mediaFolder: MediaFolder(dataDirectory: fixture.folder),
        calendar: east
    )
    let start = DigestFixture.date(day, hour: 23)
    let report = try deleter.delete(from: start, to: start.addingTimeInterval(60))

    #expect(report.fileErrors.count == 1)
    #expect(report.fileErrors.first?.contains(uncertain.lastPathComponent) == true)
    #expect(FileManager.default.fileExists(atPath: uncertain.path))
    #expect(!FileManager.default.fileExists(atPath: (plain ? sealed : export).path))
    #expect(try fixture.digests.read(day: day) == nil)
    #expect(try fixture.digests.read(day: day, limit: 3) == nil)
}

@Test(arguments: [-1, 23, 24])
func deletionDuringGenerationAfterTravelOnlyDropsAnOverlappingDay(hour: Int) async throws {
    let overlaps = hour == 23
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-10"
    try fixture.addMoment(day, hour: 23)
    try fixture.addSpeech(day, hour: 23, text: "Review the plan.")
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer])
    await generator.setBlocks()
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )
    var east = digestCalendar
    east.timeZone = try #require(TimeZone(secondsFromGMT: 6 * 3600))
    let deleter = RecentDeleter(
        database: fixture.database,
        mediaFolder: MediaFolder(dataDirectory: fixture.folder),
        calendar: east
    )
    let run = Task { try await writer.write(day: day, force: true, byHand: true) }
    await generator.waitForCall()
    let start = DigestFixture.date(day, hour: hour)
    let report = try deleter.delete(
        from: start,
        to: start.addingTimeInterval(60),
        now: start.addingTimeInterval(120)
    )
    await generator.release()

    #expect(report.fileErrors.isEmpty)
    #expect(report.records.moments == (overlaps ? 1 : 0))
    if overlaps {
        await #expect(throws: DigestFailure.deletedMeanwhile(day)) { try await run.value }
    } else {
        let outcome = try await run.value
        #expect(outcome == .written(fixture.digests.fileURL(day: day)))
    }
    #expect(fixture.digests.exists(day: day) == !overlaps)
    let export = try #require(fixture.digests.plainURL(day: day))
    #expect(FileManager.default.fileExists(atPath: export.path) == !overlaps)
    let state = try DigestStateFile.read(in: fixture.folder)
    #expect(state.isDeleted(day) == (hour == -1 || overlaps))
}

@Test func losingTheRunRecordDuringGenerationPreventsPublishingEitherCopy() async throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-10"
    try fixture.addMoment(day, hour: 12)
    try fixture.addSpeech(day, hour: 12, text: "Review the plan.")
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer])
    await generator.setBlocks()
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )
    let run = Task { try await writer.write(day: day) }
    await generator.waitForCall()
    try FileManager.default.removeItem(at: DigestStateFile.url(in: fixture.folder))
    await generator.release()

    await #expect(throws: DigestFailure.deletedMeanwhile(day)) { try await run.value }
    #expect(!fixture.digests.exists(day: day))
    let export = try #require(fixture.digests.plainURL(day: day))
    #expect(!FileManager.default.fileExists(atPath: export.path))
}

@Test(arguments: [false, true])
func aLocalDeletionSurvivesANonoverlappingUTCWriterWithTheSameDayLabel(stopped: Bool)
    async throws
{
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-10"
    let next = "2026-12-11"
    try fixture.addMoment(day, hour: 12)
    try fixture.addSpeech(day, hour: 12, text: "Review the plan.")
    try fixture.addMoment(next, hour: 1)
    var west = digestCalendar
    west.timeZone = try #require(TimeZone(secondsFromGMT: -6 * 3600))
    let deleter = RecentDeleter(
        database: fixture.database,
        mediaFolder: MediaFolder(dataDirectory: fixture.folder),
        calendar: west
    )
    let generator = FakeDigestGenerator(answers: [stopped ? "stopped" : goodDigestAnswer])
    await generator.setBlocks()
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )
    let run = Task { try await writer.write(day: day, force: true, byHand: true) }
    await generator.waitForCall()
    let report = try deleter.deleteLast(
        minutes: 5,
        now: DigestFixture.date(next, hour: 1, minute: 1)
    )
    await generator.release()
    #expect(report.records.moments == 1)
    #expect(report.fileErrors.isEmpty)
    if stopped {
        await #expect(throws: DigestFailure.stopped) { try await run.value }
    } else {
        let outcome = try await run.value
        #expect(outcome == .written(fixture.digests.fileURL(day: day)))
    }
    let state = try DigestStateFile.read(in: fixture.folder)
    #expect(state.isDeleted(day))
    let schedule = DigestSchedule(hour: 3, calendar: west)
    let morning = DigestFixture.date(next, hour: 10)
    let due = schedule.dueDays(now: morning, written: [], state: state)
    #expect(!due.contains(day))
    #expect(due.contains("2026-12-09"))
}

@Test func aFailedInvalidationRollsBackSourceDeletion() async throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-11"
    try fixture.addMoment(day, hour: 9)
    try fixture.addSpeech(day, hour: 9, text: "Review the plan.")
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer])
    await generator.setBlocks()
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )
    let run = Task { try await writer.write(day: day) }
    await generator.waitForCall()
    let status = DigestStateFile.url(in: fixture.folder)
    let manager = FileManager.default
    try manager.setAttributes([.immutable: true], ofItemAtPath: status.path)
    defer { try? manager.setAttributes([.immutable: false], ofItemAtPath: status.path) }
    let now = DigestFixture.date(day, hour: 10)
    #expect(throws: (any Error).self) { try fixture.deleter.deleteLast(minutes: 90, now: now) }
    try manager.setAttributes([.immutable: false], ofItemAtPath: status.path)
    let report = try fixture.deleter.deleteLast(minutes: 90, now: now)
    await generator.release()
    #expect(report.records.moments == 1)
    await #expect(throws: DigestFailure.deletedMeanwhile(day)) { try await run.value }
    #expect(!fixture.digests.exists(day: day))
    let plain = try #require(fixture.digests.plainURL(day: day))
    #expect(!manager.fileExists(atPath: plain.path))
}

@Test func aFailedUnlinkAfterTravelCannotExposeTheDeletedDigest() throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    let day = "2026-12-10"
    try fixture.digests.write("deleted content", day: day)
    #expect(try fixture.digests.read(day: day) == "deleted content")
    let sealed = fixture.digests.fileURL(day: day)
    let manager = FileManager.default
    try manager.setAttributes([.immutable: true], ofItemAtPath: sealed.path)
    defer { try? manager.setAttributes([.immutable: false], ofItemAtPath: sealed.path) }
    var east = digestCalendar
    east.timeZone = try #require(TimeZone(secondsFromGMT: 6 * 3600))
    let deleter = RecentDeleter(
        database: fixture.database,
        mediaFolder: MediaFolder(dataDirectory: fixture.folder),
        calendar: east
    )
    let start = DigestFixture.date(day, hour: 23)
    let report = try deleter.delete(from: start, to: start.addingTimeInterval(60))
    #expect(report.fileErrors.contains { $0.contains(sealed.lastPathComponent) })
    #expect(manager.fileExists(atPath: sealed.path))
    try DigestStateFile.update(in: fixture.folder) { $0.prune(before: "2027-01-30") }
    let status = DigestStateFile.url(in: fixture.folder)
    try manager.removeItem(at: status)
    #expect(try fixture.digests.read(day: day) == nil)
    #expect(try fixture.digests.read(day: day, limit: 3) == nil)
    try DigestStateFile.write(DigestState(), in: fixture.folder)
    #expect(try fixture.digests.read(day: day) == nil)
    #expect(try fixture.digests.read(day: day, limit: 3) == nil)
}

@Test(arguments: [true, false])
func aBrokenUnusedDigestStatusDoesNotBlockDeletion(malformed: Bool) throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    let day = "2026-12-10"
    try fixture.addMoment(day, hour: 9)
    let status = DigestStateFile.url(in: fixture.folder)
    try Data((malformed ? "{" : "{}").utf8).write(to: status)
    let manager = FileManager.default
    try manager.setAttributes([.immutable: true], ofItemAtPath: status.path)
    defer { try? manager.setAttributes([.immutable: false], ofItemAtPath: status.path) }
    let report = try fixture.deleter.deleteLast(minutes: 90, now: DigestFixture.date(day, hour: 10))
    #expect(report.records.moments == 1)
    #expect(report.fileErrors.isEmpty)
}

@Test func aMalformedStatusCannotRestoreAnUnlinkableDigestAfterRepair() throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    let day = "2026-12-11"
    try fixture.addMoment(day, hour: 9)
    try fixture.digests.write("previous", day: day)
    let sealed = fixture.digests.fileURL(day: day)
    let status = DigestStateFile.url(in: fixture.folder)
    try Data("{".utf8).write(to: status)
    let manager = FileManager.default
    try manager.setAttributes([.immutable: true], ofItemAtPath: sealed.path)
    defer { try? manager.setAttributes([.immutable: false], ofItemAtPath: sealed.path) }
    let report = try fixture.deleter.deleteLast(minutes: 90, now: DigestFixture.date(day, hour: 10))
    #expect(report.records.moments == 1)
    #expect(report.fileErrors.contains { $0.contains(sealed.lastPathComponent) })
    #expect(report.fileErrors.contains { $0.contains(DigestStateFile.fileName) })
    #expect(try String(contentsOf: status, encoding: .utf8) == "{")
    try DigestStateFile.write(DigestState(), in: fixture.folder)
    #expect(try fixture.digests.read(day: day) == nil)
}

@Test func restoringAPendingStatusCannotUndoANewerDeletionEvenWithForce() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    let day = "2026-12-11"
    try fixture.addMoment(day, hour: 9)
    try fixture.addSpeech(day, hour: 9, text: "Review the plan.")
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer])
    await generator.setBlocks()
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )
    let run = Task { try await writer.write(day: day, force: true, byHand: true) }
    await generator.waitForCall()
    let status = DigestStateFile.url(in: fixture.folder)
    let saved = try Data(contentsOf: status)
    let report = try fixture.deleter.deleteLast(minutes: 90, now: DigestFixture.date(day, hour: 10))
    #expect(report.records.moments == 1)
    try saved.write(to: status, options: .atomic)
    await generator.release()
    await #expect(throws: DigestFailure.deletedMeanwhile(day)) { try await run.value }
    #expect(!fixture.digests.exists(day: day))
}

@Test func onlyAFreshForcedDigestClearsTheIndependentDeletionAfterStatusLoss() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    let day = "2026-12-11"
    try fixture.addMoment(day, hour: 9)
    try fixture.digests.write("previous", day: day)
    let sealed = fixture.digests.fileURL(day: day)
    let manager = FileManager.default
    try manager.setAttributes([.immutable: true], ofItemAtPath: sealed.path)
    defer { try? manager.setAttributes([.immutable: false], ofItemAtPath: sealed.path) }
    let report = try fixture.deleter.deleteLast(minutes: 90, now: DigestFixture.date(day, hour: 10))
    #expect(report.records.moments == 1)
    try manager.setAttributes([.immutable: false], ofItemAtPath: sealed.path)
    try manager.removeItem(at: DigestStateFile.url(in: fixture.folder))
    let watch = try #require(DatabaseFileWatch(dataDirectory: fixture.folder))
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: FakeDigestGenerator(answers: [goodDigestAnswer])
    )
    let empty = try await writer.writeFromCommand(day: day, force: true, databaseWatch: watch)
    #expect(empty == .nothingRecorded)
    #expect(try fixture.digests.read(day: day) == nil)
    try fixture.addMoment(day, hour: 11)
    let outcome = try await writer.writeFromCommand(day: day, force: true, databaseWatch: watch)
    #expect(outcome == .written(sealed))
    let fresh = try #require(try fixture.digests.read(day: day))
    #expect(fresh.contains("11:00 hour · 1 screen moment"))
    #expect(!fresh.contains("previous"))
    try manager.removeItem(at: DigestStateFile.url(in: fixture.folder))
    #expect(try fixture.digests.read(day: day) == fresh)
}

private enum Rewrite: CaseIterable {
    case none, sealedOnly, both
}

@Test(arguments: [false, true], Rewrite.allCases)
private func crossMidnightCleanupSurvivesSourceDeletion(brokenConfig: Bool, rewrite: Rewrite)
    async throws
{
    try await verifyCrossMidnightCleanup(
        brokenConfig: brokenConfig,
        rewrite: rewrite,
        relative: false
    )
}

@Test(arguments: [false, true], Rewrite.allCases)
private func delayedDeleteLastRecoversCrossMidnightExports(brokenConfig: Bool, rewrite: Rewrite)
    async throws
{
    try await verifyCrossMidnightCleanup(
        brokenConfig: brokenConfig,
        rewrite: rewrite,
        relative: true
    )
}

private func verifyCrossMidnightCleanup(brokenConfig: Bool, rewrite: Rewrite, relative: Bool)
    async throws
{
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let previous = "2026-12-10"
    let current = "2026-12-11"
    let midnight = DigestFixture.date(current, hour: 0)
    let end = midnight.addingTimeInterval(60)
    let config = ConfigFile.url(in: fixture.folder)
    let settings = try Data(contentsOf: config)
    let manager = FileManager.default
    let prior = try #require(fixture.digests.plainURL(day: previous))
    let unrelated = try #require(fixture.digests.plainURL(day: "2026-12-09"))
    try fixture.database.transcripts.insert(
        TranscriptRecord(
            stream: .mic,
            startedAt: midnight.addingTimeInterval(-2),
            endedAt: midnight.addingTimeInterval(5),
            speaker: "Sam",
            text: "Review the layout."
        )
    )
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: FakeDigestGenerator(answers: [goodDigestAnswer, goodDigestAnswer])
    )
    for day in [previous, current] {
        let outcome = try await writer.write(day: day)
        try #require(outcome == .written(fixture.digests.fileURL(day: day)))
    }
    try fixture.digests.write("unrelated", day: "2026-12-09")
    if brokenConfig {
        try Data("{".utf8).write(to: config)
    } else {
        try manager.setAttributes([.immutable: true], ofItemAtPath: prior.path)
    }
    defer { try? manager.setAttributes([.immutable: false], ofItemAtPath: prior.path) }
    let report =
        relative
        ? try fixture.deleter.deleteLast(minutes: 1, now: end)
        : try fixture.deleter.delete(from: midnight, to: end, now: end)
    #expect(report.records.transcriptSegments == 1)
    #expect(report.digestsDeleted == [previous, current])
    #expect(!report.fileErrors.isEmpty)
    #expect(manager.fileExists(atPath: prior.path))
    try settings.write(to: config)
    try manager.setAttributes([.immutable: false], ofItemAtPath: prior.path)
    try manager.removeItem(at: DigestStateFile.url(in: fixture.folder))
    if rewrite != .none {
        try fixture.addMoment(previous, hour: 10)
        let sealedOnly = DigestFolder(
            dataDirectory: fixture.folder,
            calendar: digestCalendar,
            files: fixture.files
        )
        let replacement = DigestWriter(
            database: fixture.database,
            folder: rewrite == .both ? fixture.digests : sealedOnly,
            generator: FakeDigestGenerator(answers: [goodDigestAnswer])
        )
        let outcome = try await replacement.write(day: previous, force: true, byHand: true)
        try #require(outcome == .written(fixture.digests.fileURL(day: previous)))
    }
    var east = digestCalendar
    east.timeZone = try #require(TimeZone(secondsFromGMT: 6 * 3600))
    let deleter = RecentDeleter(
        database: fixture.database,
        mediaFolder: MediaFolder(dataDirectory: fixture.folder),
        calendar: east
    )
    let retry =
        relative
        ? try deleter.deleteLast(minutes: 1, now: end.addingTimeInterval(86400.5))
        : try deleter.delete(from: midnight, to: end, now: end)
    #expect(retry.fileErrors.isEmpty)
    #expect(retry.records.transcriptSegments == 0)
    let expected = (rewrite == .both ? [] : [previous]) + (brokenConfig ? [current] : [])
    #expect(retry.plainDigestsDeleted == expected)
    #expect(manager.fileExists(atPath: prior.path) == (rewrite == .both))
    #expect((try fixture.digests.read(day: previous) != nil) == (rewrite != .none))
    #expect(try String(contentsOf: unrelated, encoding: .utf8) == "unrelated")
}

@Test func crossMidnightCleanupRetriesOnlyTheExpandedSecondsAfterTravel() throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let previous = "2026-11-01"
    let next = "2026-11-02"
    let midnight = DigestFixture.date(next, hour: 6)
    let end = midnight.addingTimeInterval(60)
    var chicago = digestCalendar
    chicago.timeZone = try #require(TimeZone(identifier: "America/Chicago"))
    let digests = DigestFolder(
        dataDirectory: fixture.folder,
        calendar: chicago,
        files: fixture.files,
        plainFolder: fixture.plainFolder
    )
    try digests.write("overlap", day: previous)
    try digests.write("current", day: next)
    let sealed = digests.fileURL(day: previous)
    let manager = FileManager.default
    try manager.setAttributes([.immutable: true], ofItemAtPath: sealed.path)
    defer { try? manager.setAttributes([.immutable: false], ofItemAtPath: sealed.path) }
    try fixture.database.transcripts.insert(
        TranscriptRecord(
            stream: .mic,
            startedAt: midnight.addingTimeInterval(-2),
            endedAt: midnight.addingTimeInterval(5),
            speaker: "Sam",
            text: "Review the layout."
        )
    )
    let first = try fixture.deleter.delete(from: midnight, to: end, now: end)
    #expect(first.records.transcriptSegments == 1)
    #expect(first.fileErrors.contains { $0.contains(sealed.lastPathComponent) })
    try manager.setAttributes([.immutable: false], ofItemAtPath: sealed.path)
    let unrelated = try fixture.deleter.delete(
        from: midnight.addingTimeInterval(3600),
        to: midnight.addingTimeInterval(3660)
    )
    #expect(unrelated.digestsDeleted.isEmpty)
    #expect(manager.fileExists(atPath: sealed.path))
    let retry = try fixture.deleter.delete(from: midnight, to: end, now: end)
    #expect(retry.fileErrors.isEmpty)
    #expect(retry.digestsDeleted == [previous])
    #expect(!manager.fileExists(atPath: sealed.path))
    #expect(retry.plainDigestsDeleted.isEmpty)
}

@Test(arguments: ["disabled", "moved", "replaced", "different"])
func delayedRetryWaitsForTheOriginalExportFolder(change: String) throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-10"
    let now = DigestFixture.date(day, hour: 23, minute: 59)
    let manager = FileManager.default
    let config = ConfigFile.url(in: fixture.folder)
    let settings = try Data(contentsOf: config)
    let original = try #require(fixture.plainFolder)
    let other = fixture.folder.appendingPathComponent("other")
    let plain = try #require(fixture.digests.plainURL(day: day))
    try fixture.digests.write("original", day: day)
    try manager.setAttributes([.immutable: true], ofItemAtPath: plain.path)
    defer { try? manager.setAttributes([.immutable: false], ofItemAtPath: plain.path) }
    let first = try fixture.deleter.deleteLast(minutes: 5, now: now)
    #expect(first.fileErrors.contains { $0.contains(plain.lastPathComponent) })
    try manager.setAttributes([.immutable: false], ofItemAtPath: plain.path)
    switch change {
    case "disabled":
        try Data("{}".utf8).write(to: config)
    case "different":
        try manager.createDirectory(at: other, withIntermediateDirectories: false)
        let changed = UserSettings(
            digest: DigestSettings(enabled: true, plainTextFolder: other.path)
        )
        try JSONEncoder().encode(changed).write(to: config)
    default:
        try manager.moveItem(at: original, to: other)
        if change == "replaced" {
            try manager.createDirectory(at: original, withIntermediateDirectories: false)
        }
    }
    let blocked = try fixture.deleter.deleteLast(minutes: 5, now: now.addingTimeInterval(600))
    #expect(blocked.fileErrors.contains { $0.contains("Plain text may remain") })
    #expect(blocked.plainDigestsDeleted.isEmpty)
    try settings.write(to: config)
    if change == "replaced" { try manager.removeItem(at: original) }
    if change == "moved" || change == "replaced" {
        try manager.moveItem(at: other, to: original)
    }
    #expect(try String(contentsOf: plain, encoding: .utf8) == "original")
    let retry = try fixture.deleter.deleteLast(minutes: 5, now: now.addingTimeInterval(1200))
    #expect(retry.fileErrors.isEmpty)
    #expect(retry.plainDigestsDeleted == [day])
    #expect(!manager.fileExists(atPath: plain.path))
}

@Test(arguments: [true, false])
func aMissingExportFolderBeforeTheFirstExportDoesNotBlockFutureDeletes(brokenConfig: Bool) throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let config = ConfigFile.url(in: fixture.folder)
    if brokenConfig { try Data("{".utf8).write(to: config) }
    let now = DigestFixture.date("2026-12-11", hour: 0)
    try fixture.addMoment("2026-12-10", hour: 23)
    let first = try fixture.deleter.deleteLast(minutes: 90, now: now)
    #expect(first.records.moments == 1)
    #expect(first.fileErrors.contains { $0.contains("config.json") } == brokenConfig)
    if !brokenConfig { #expect(first.fileErrors.isEmpty) }
    try Data("{}".utf8).write(to: config)
    let retry = try fixture.deleter.deleteLast(minutes: 1, now: now.addingTimeInterval(120))
    #expect(retry.fileErrors.isEmpty)
}

@Test func aDamagedCleanupJournalIdentifiesTheFileToRepair() throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try Data("{".utf8).write(to: fixture.folder.appendingPathComponent("digest-cleanup.json"))
    do {
        try fixture.deleter.deleteLast(minutes: 1)
        Issue.record("Expected the unreadable cleanup journal to stop deletion")
    } catch let error as DigestFailure {
        #expect(error.description.contains("digest-cleanup.json"))
        #expect(!error.description.contains("digest-deletions.json"))
    }
}

private func selectExport(_ folder: URL?, for fixture: DigestFixture) throws -> DigestFolder {
    let settings = UserSettings(
        digest: DigestSettings(enabled: folder != nil, plainTextFolder: folder?.path)
    )
    try JSONEncoder().encode(settings).write(to: ConfigFile.url(in: fixture.folder))
    return DigestFolder(
        dataDirectory: fixture.folder,
        calendar: digestCalendar,
        files: fixture.files,
        plainFolder: folder
    )
}

@Test(arguments: [true, false])
func switchingOrDisablingExportsBeforeDeletionKeepsEveryDestinationPending(disabled: Bool)
    throws
{
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-10"
    let first = try #require(fixture.plainFolder)
    let second = fixture.folder.appendingPathComponent("second-export")
    let third = fixture.folder.appendingPathComponent("third-export")
    let start = DigestFixture.date(day, hour: 9)
    let end = start.addingTimeInterval(60)
    try fixture.digests.write("first version", day: day)
    let other = try selectExport(second, for: fixture)
    try other.write("second version", day: day)
    let selected = try selectExport(disabled ? nil : third, for: fixture)
    if !disabled { try selected.write("third version", day: day) }
    let original = try #require(fixture.digests.plainURL(day: day))
    let alternate = try #require(other.plainURL(day: day))
    let report = try fixture.deleter.delete(from: start, to: end)
    #expect(report.digestsDeleted == [day])
    #expect(report.plainDigestsDeleted == (disabled ? [] : [day]))
    #expect(report.fileErrors.contains { $0.contains("2 previous export folders") })
    #expect(!report.fileErrors.joined().contains(fixture.folder.path))
    #expect(try String(contentsOf: original, encoding: .utf8) == "first version")
    #expect(try String(contentsOf: alternate, encoding: .utf8) == "second version")
    let ledger = fixture.folder.appendingPathComponent("digest-cleanup.json")
    let text = try String(contentsOf: ledger, encoding: .utf8)
    #expect(!text.contains(first.lastPathComponent))
    #expect(!text.contains(second.lastPathComponent))

    _ = try selectExport(first, for: fixture)
    let partial = try fixture.deleter.delete(from: start, to: end)
    #expect(partial.plainDigestsDeleted == [day])
    #expect(partial.fileErrors.contains { $0.contains("one previous export folder") })
    #expect(!FileManager.default.fileExists(atPath: original.path))
    #expect(try String(contentsOf: alternate, encoding: .utf8) == "second version")
    _ = try selectExport(second, for: fixture)
    let complete = try fixture.deleter.delete(from: start, to: end)
    #expect(complete.plainDigestsDeleted == [day])
    #expect(complete.fileErrors.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: alternate.path))
    _ = try selectExport(nil, for: fixture)
    let again = try fixture.deleter.delete(from: start, to: end)
    #expect(again.fileErrors.isEmpty)
}

@Test func retryingAnExactRangePreservesAFreshManualDigestAndItsExport() async throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-10"
    let start = DigestFixture.date(day, hour: 9)
    let end = start.addingTimeInterval(60)
    try fixture.digests.write("first version", day: day)
    _ = try selectExport(nil, for: fixture)
    let unrelated = try fixture.deleter.delete(
        from: start.addingTimeInterval(-86400),
        to: end.addingTimeInterval(-86400)
    )
    #expect(unrelated.fileErrors.isEmpty)
    let first = try fixture.deleter.delete(from: start, to: end)
    try #require(first.fileErrors.contains { $0.contains("Plain text may remain") })
    _ = try selectExport(fixture.plainFolder, for: fixture)
    try fixture.addMoment(day, hour: 11)
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: FakeDigestGenerator(answers: [goodDigestAnswer])
    )
    _ = try await writer.write(day: day, force: true, byHand: true)
    let expected = try #require(try fixture.text(of: day))
    let plain = try #require(fixture.digests.plainURL(day: day))
    let retry = try fixture.deleter.delete(from: start, to: end)
    #expect(retry.fileErrors.isEmpty)
    #expect(retry.plainDigestsDeleted.isEmpty)
    #expect(retry.digestsDeleted.isEmpty)
    #expect(try fixture.text(of: day) == expected)
    #expect(try String(contentsOf: plain, encoding: .utf8) == expected)
}

@Test func cleanupWithoutAnIdentityNeverAdoptsTheConfiguredFolder() throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-10"
    let start = DigestFixture.date(day, hour: 9)
    let end = start.addingTimeInterval(60)
    try fixture.digests.write("different destination", day: day)
    let plain = try #require(fixture.digests.plainURL(day: day))
    let ledger = fixture.folder.appendingPathComponent("digest-cleanup.json")
    let entry: [String: Any] = [
        "requestedStart": start.timeIntervalSinceReferenceDate,
        "requestedEnd": end.timeIntervalSinceReferenceDate,
        "expandedStart": start.timeIntervalSinceReferenceDate,
        "expandedEnd": end.timeIntervalSinceReferenceDate,
        "generation": 1,
        "needsPlainFolder": true,
    ]
    let legacy: [String: Any] = ["generation": 1, "entries": [entry]]
    try JSONSerialization.data(withJSONObject: legacy).write(to: ledger)
    for _ in 0..<2 {
        let retry = try fixture.deleter.delete(from: start, to: end)
        #expect(retry.plainDigestsDeleted.isEmpty)
        #expect(
            retry.fileErrors.contains { $0.contains("cannot identify") && $0.contains("manually") }
        )
        #expect(!retry.fileErrors.joined().contains(fixture.folder.path))
        #expect(try String(contentsOf: plain, encoding: .utf8) == "different destination")
    }
}

@Test func anEditedExportRemainsProtectedWhenTheOriginalFolderReturns() throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-10"
    let start = DigestFixture.date(day, hour: 9)
    let end = start.addingTimeInterval(60)
    try fixture.digests.write("original", day: day)
    let file = try #require(fixture.digests.plainURL(day: day))
    let other = fixture.folder.appendingPathComponent("unrelated-export")
    let changed = try selectExport(other, for: fixture)
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
    let unrelated = try #require(changed.plainURL(day: day))
    try Data("separate notes".utf8).write(to: unrelated)
    let initial = try fixture.deleter.delete(from: start, to: end)
    #expect(initial.fileErrors.contains { $0.contains("previous export folder") })
    #expect(try String(contentsOf: unrelated, encoding: .utf8) == "separate notes")
    let handle = try FileHandle(forWritingTo: file)
    try handle.write(contentsOf: Data("modified".utf8))
    try handle.close()
    _ = try selectExport(fixture.plainFolder, for: fixture)
    let retry = try fixture.deleter.delete(from: start, to: end)
    #expect(retry.plainDigestsDeleted.isEmpty)
    #expect(retry.fileErrors.contains { $0.contains("Plain text may remain") })
    #expect(!retry.fileErrors.joined().contains(fixture.folder.path))
    #expect(try String(contentsOf: file, encoding: .utf8) == "modified")
    #expect(try String(contentsOf: unrelated, encoding: .utf8) == "separate notes")
}
