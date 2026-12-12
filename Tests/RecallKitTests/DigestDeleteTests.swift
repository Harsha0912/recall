import Foundation
import RecallStorage
import Testing

@testable import RecallKit

@Test func deletingARangeDeletesTheDigestOfEveryDayItTouches() throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    for day in ["2026-12-09", "2026-12-10", "2026-12-11", "2026-12-12"] {
        try fixture.digests.write("# Digest for \(day)", day: day)
    }
    try fixture.addMoment("2026-12-10", hour: 23)
    let deleter = RecentDeleter(
        database: fixture.database,
        mediaFolder: MediaFolder(dataDirectory: fixture.folder),
        calendar: digestCalendar
    )

    let report = try deleter.delete(
        from: DigestFixture.date("2026-12-10", hour: 23, minute: 30),
        to: DigestFixture.date("2026-12-11", hour: 1),
        now: DigestFixture.date("2026-12-12", hour: 12)
    )

    #expect(report.digestsDeleted == ["2026-12-10", "2026-12-11"])
    #expect(fixture.digests.days() == ["2026-12-09", "2026-12-12"])
    #expect(report.summary.contains("Also deleted the digests for 2026-12-10, 2026-12-11."))
    let state = try DigestStateFile.read(in: fixture.folder)
    #expect(state.skipped == ["2026-12-10": .deleted, "2026-12-11": .deleted])
}

@Test func deletingTheLastMinutesMarksTodaySoItIsNeverWrittenByItself() throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    let now = DigestFixture.date("2026-12-12", hour: 12)
    let deleter = RecentDeleter(
        database: fixture.database,
        mediaFolder: MediaFolder(dataDirectory: fixture.folder),
        calendar: digestCalendar
    )

    let report = try deleter.deleteLast(minutes: 15, now: now)

    #expect(report.digestsDeleted.isEmpty)
    #expect(!report.summary.contains("digest"))
    let state = try DigestStateFile.read(in: fixture.folder)
    #expect(state.skipped == ["2026-12-12": .deleted])
    let tomorrow = DigestFixture.date("2026-12-13", hour: 4)
    let due = DigestSchedule(hour: 3, calendar: digestCalendar)
        .dueDays(now: tomorrow, written: [], state: state)
    #expect(!due.contains("2026-12-12"))
}

@Test func oneDeletedDigestIsNamedInTheReport() throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.digests.write("# Digest", day: "2026-12-12")
    let deleter = RecentDeleter(
        database: fixture.database,
        mediaFolder: MediaFolder(dataDirectory: fixture.folder),
        calendar: digestCalendar
    )

    let report = try deleter.deleteLast(
        minutes: 60,
        now: DigestFixture.date("2026-12-12", hour: 12)
    )

    #expect(report.summary.hasSuffix("Also deleted the digest for 2026-12-12."))
}
