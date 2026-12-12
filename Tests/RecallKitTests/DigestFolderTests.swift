import Foundation
import RecallStorage
import Testing

@testable import RecallKit

@Test func onlyRealDayFilesAreListed() throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.digests.write("# a", day: "2026-12-11")
    let other = fixture.digests.url
    try Data().write(to: other.appendingPathComponent("notes.md.enc"))
    try Data().write(to: other.appendingPathComponent("2026-02-30.md.enc"))
    try Data().write(to: other.appendingPathComponent("2026-12-10.md"))

    #expect(fixture.digests.days() == ["2026-12-11"])
}

@Test func readingDecryptsIsCappedAndSaysSo() throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.digests.write(String(repeating: "x", count: 100), day: "2026-12-11")

    #expect(
        try fixture.digests.read(day: "2026-12-11", limit: 100)
            == String(repeating: "x", count: 100)
    )
    #expect(
        try fixture.digests.read(day: "2026-12-11", limit: 10)
            == "xxxxxxxxxx\n\n(The digest was cut to fit.)"
    )
    #expect(try fixture.digests.read(day: "2026-12-12", limit: 10) == nil)
}

@Test func aDigestCannotBeReadWithAnotherKeyOrWithoutOne() throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.digests.write("# secret plans", day: "2026-12-11")
    let otherKey = DatabaseKey.random()
    let folder = fixture.folder
    let stranger = DigestFolder(
        dataDirectory: folder,
        files: LazyMediaFiles { try EncryptedFileStore(dataDirectory: folder, key: otherKey) }
    )

    #expect(throws: EncryptedFileError.damaged) { try stranger.read(day: "2026-12-11") }
    #expect(throws: DigestFailure.noKey) {
        try DigestFolder(dataDirectory: folder).read(day: "2026-12-11")
    }
    #expect(MediaFolder(dataDirectory: folder).hasFiles())
}

@Test func sealingRoundTripsEmptySmallAndManyChunks() throws {
    let store = try EncryptedFileStore(
        dataDirectory: FileManager.default.temporaryDirectory,
        key: DatabaseKey.random(),
        chunkSize: 16
    )
    for size in [0, 1, 16, 17, 100] {
        let text = Data((0..<size).map { UInt8($0 % 251) })
        #expect(try store.opened(store.sealed(text)) == text)
    }
    var sealed = try store.sealed(Data(repeating: 7, count: 40))
    sealed.removeLast()
    #expect(throws: EncryptedFileError.self) { try store.opened(sealed) }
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
            until: DigestFixture.date("2027-01-01", hour: 0),
            in: digestCalendar
        ) == ["2026-12-30", "2026-12-31"]
    )
}
