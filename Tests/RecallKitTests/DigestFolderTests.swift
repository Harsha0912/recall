import Foundation
import Testing

@testable import RecallKit

@Test func onlyRealDayFilesAreListed() throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.digests.write("# a", day: "2026-12-11")
    let other = fixture.digests.url
    try Data().write(to: other.appendingPathComponent("notes.md"))
    try Data().write(to: other.appendingPathComponent("2026-02-30.md"))
    try Data().write(to: other.appendingPathComponent("2026-12-10.txt"))

    #expect(fixture.digests.days() == ["2026-12-11"])
}

@Test func readingIsCappedAndSaysSo() throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.digests.write(String(repeating: "x", count: 100), day: "2026-12-11")

    #expect(
        fixture.digests.read(day: "2026-12-11", limit: 100) == String(repeating: "x", count: 100)
    )
    #expect(
        fixture.digests.read(day: "2026-12-11", limit: 10)
            == "xxxxxxxxxx\n\n(The digest was cut to fit.)"
    )
    #expect(fixture.digests.read(day: "2026-12-12", limit: 10) == nil)
}

@Test func dayNamesFollowTheCalendar() throws {
    let interval = try #require(DigestDay.interval(of: "2026-03-08", in: digestCalendar))

    #expect(DigestDay.name(of: interval.start, in: digestCalendar) == "2026-03-08")
    #expect(interval.duration == 86_400)
    #expect(DigestDay.interval(of: "2026-13-01", in: digestCalendar) == nil)
    #expect(DigestDay.interval(of: "../../etc", in: digestCalendar) == nil)
    #expect(
        DigestDay.days(
            from: DigestFixture.date("2026-12-30", hour: 23),
            through: DigestFixture.date("2027-01-01", hour: 0),
            in: digestCalendar
        ) == ["2026-12-30", "2026-12-31", "2027-01-01"]
    )
}
