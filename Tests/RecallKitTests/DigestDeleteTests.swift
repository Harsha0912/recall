import Foundation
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
    let partial = fixture.digests.url.appendingPathComponent(".2026-12-11.ABC.partial")
    try Data("half a digest".utf8).write(to: partial)

    _ = fixture.digests.delete(overlapping: .distantPast, to: .distantPast)

    #expect(!FileManager.default.fileExists(atPath: partial.path))
    #expect(fixture.digests.days() == ["2026-12-10"])
}
