import Darwin
import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallKit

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
            $0.contains(plain.path) && $0.contains("Plain text may remain")
        }
    )
    #expect(try String(contentsOf: plain, encoding: .utf8) == (stripMetadata ? "draft" : "notes"))
}
