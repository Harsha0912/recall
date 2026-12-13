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

@Test func plainExportsPreserveAnExistingFoldersPermissions() throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let folder = try #require(fixture.plainFolder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)

    try fixture.digests.write("first", day: "2026-12-11")
    try fixture.digests.write("second", day: "2026-12-11")

    let attributes = try FileManager.default.attributesOfItem(atPath: folder.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o755)
    let plain = try #require(fixture.digests.plainURL(day: "2026-12-11"))
    #expect(try String(contentsOf: plain, encoding: .utf8) == "second")
}

@Test func plainExportsRefuseUnrelatedFilesDirectoriesAndSymlinks() throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let folder = try #require(fixture.plainFolder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let unrelated = folder.appendingPathComponent("2026-12-09.md")
    try Data("my notes".utf8).write(to: unrelated)
    let directory = folder.appendingPathComponent("2026-12-10.md")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let inside = directory.appendingPathComponent("keep")
    try Data("inside".utf8).write(to: inside)
    let link = folder.appendingPathComponent("2026-12-11.md")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: unrelated)

    for day in ["2026-12-09", "2026-12-10", "2026-12-11"] {
        #expect(throws: CocoaError.self) { try fixture.digests.write("export", day: day) }
    }

    #expect(try String(contentsOf: unrelated, encoding: .utf8) == "my notes")
    #expect(try String(contentsOf: inside, encoding: .utf8) == "inside")
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == unrelated.path)
}

@Test func plainExportsRefuseAnotherDataFoldersExports() throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    try fixture.digests.write("first owner", day: "2026-12-11")
    let other = DigestFolder(
        dataDirectory: fixture.folder.appendingPathComponent("other-data"),
        calendar: digestCalendar,
        files: fixture.files,
        plainFolder: fixture.plainFolder
    )

    #expect(throws: CocoaError.self) { try other.write("other owner", day: "2026-12-11") }
    #expect(try fixture.text(of: "2026-12-11") == "first owner")
}

@Test func aPlainRewriteRejectsHardLinksAndPreservesTheSealedDigest() throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-11"
    let digests = fixture.digests
    try digests.write("one", day: day)
    try digests.write("two", day: day)
    let plain = try #require(digests.plainURL(day: day))
    let other = fixture.folder.appendingPathComponent("link.md")
    try FileManager.default.linkItem(at: plain, to: other)
    #expect(throws: CocoaError.self) { try digests.write("three", day: day) }
    #expect(try digests.read(day: day) == "two")
    #expect(try String(contentsOf: other, encoding: .utf8) == "two")
}

@Test func deletingWithMissingDigestFoldersIsHarmless() throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }

    let removal = fixture.digests.delete(overlapping: .distantPast, to: .distantFuture)

    #expect(removal.failures.isEmpty)
}

@Test func anUnreadableExportFolderIsReportedAndSealedDeletionContinues() throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let folder = try #require(fixture.plainFolder)
    let day = "2026-12-11"
    try fixture.digests.write("owned", day: day)
    let files = FileManager.default
    try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
    defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }

    let removal = fixture.digests.delete(overlapping: .distantPast, to: .distantFuture)

    #expect(removal.failures.count == 1)
    #expect(removal.plain.isEmpty)
    #expect(removal.sealed == [day])
    try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    let plain = try #require(fixture.digests.plainURL(day: day))
    #expect(try String(contentsOf: plain, encoding: .utf8) == "owned")
    let retry = fixture.digests.delete(overlapping: .distantPast, to: .distantFuture)
    #expect(retry.plain == [day])
    #expect(retry.failures.isEmpty)
}

@Test func deletingRejectsASubstitutedDigestFolder() throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-11"
    try fixture.digests.write("owned", day: day)
    let files = FileManager.default
    let folder = fixture.digests.url
    let moved = fixture.folder.appendingPathComponent("moved")
    try files.moveItem(at: folder, to: moved)
    try files.createSymbolicLink(at: folder, withDestinationURL: moved)

    let removal = fixture.digests.delete(overlapping: .distantPast, to: .distantFuture)

    #expect(removal.failures.count == 1)
    #expect(removal.sealed.isEmpty)
    #expect(removal.plain == [day])
    #expect(fixture.digests.exists(day: day))
}

@Test(arguments: [true, false])
func anUnrelatedSealedTargetBlocksBothCopies(directory: Bool) throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-11"
    let target = fixture.digests.fileURL(day: day)
    let plain = try #require(fixture.digests.plainURL(day: day))
    try FileManager.default.createDirectory(
        at: fixture.digests.url,
        withIntermediateDirectories: true
    )
    if directory {
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
    } else {
        try Data("unrelated".utf8).write(to: target)
    }
    #expect(throws: (any Error).self) { try fixture.digests.write("private", day: day) }
    #expect(!FileManager.default.fileExists(atPath: plain.path))
    if !directory {
        #expect(try String(contentsOf: target, encoding: .utf8) == "unrelated")
    }
}

@Test func aLateExportConflictReportsTheSealedCopyAndKeepsUnrelatedText() throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-11"
    let plain = try #require(fixture.digests.plainURL(day: day))
    let folder = DigestFolder(
        dataDirectory: fixture.folder,
        calendar: digestCalendar,
        files: LazyMediaFiles {
            try Data("unrelated".utf8).write(to: plain)
            return try fixture.files.store()
        },
        plainFolder: fixture.plainFolder
    )
    do {
        try folder.write("private", day: day)
        Issue.record("Expected an export conflict")
    } catch DigestFailure.exportFailed {
    }
    #expect(try folder.read(day: day) == "private")
    #expect(try String(contentsOf: plain, encoding: .utf8) == "unrelated")
}

@Test func aFailedSealedRenameLeavesThePreviousPlainCopyAlone() throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-11"
    let sealed = fixture.digests.fileURL(day: day)
    let plain = try #require(fixture.digests.plainURL(day: day))
    try fixture.digests.write("previous", day: day)
    let manager = FileManager.default
    try manager.setAttributes([.immutable: true], ofItemAtPath: sealed.path)
    defer { try? manager.setAttributes([.immutable: false], ofItemAtPath: sealed.path) }
    #expect(throws: POSIXError.self) { try fixture.digests.write("new", day: day) }
    #expect(try fixture.digests.read(day: day) == "previous")
    #expect(try String(contentsOf: plain, encoding: .utf8) == "previous")
}

@Test func revocationWhileOpeningTheKeyPreventsPlainExport() throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-11"
    let folder = DigestFolder(
        dataDirectory: fixture.folder,
        calendar: digestCalendar,
        files: LazyMediaFiles {
            try Data("{}".utf8).write(to: ConfigFile.url(in: fixture.folder))
            return try fixture.files.store()
        },
        plainFolder: fixture.plainFolder
    )
    #expect(throws: DigestFailure.settingsChanged) { try folder.write("private", day: day) }
    #expect(!folder.exists(day: day))
    #expect(try folder.read(day: day) == nil)
    let plain = try #require(fixture.plainFolder)
    #expect(try FileManager.default.contentsOfDirectory(atPath: plain.path).isEmpty)
}
