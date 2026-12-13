import Foundation
import RecallStorage
import Testing

@testable import RecallDrive
@testable import RecallKit

private struct RestoreFixture {
    let media = MediaFolder(
        dataDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-restore-tests-\(UUID().uuidString)")
    )
    let file = "media/video/2026-12-01/clip.mov.enc"

    func restorer(_ drive: ScriptedDrive) -> MediaRestorer {
        MediaRestorer(
            drive: DriveClient(transport: drive, accessToken: { "t" }),
            mediaFolder: media
        )
    }

    func stored() throws -> Data {
        try Data(contentsOf: try media.url(for: file))
    }
}

@Test func restoringSkipsAFileThatIsAlreadyHere() async throws {
    let fixture = RestoreFixture()
    let url = try fixture.media.url(for: fixture.file)
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try Data("here".utf8).write(to: url)
    let drive = ScriptedDrive([])

    #expect(try await fixture.restorer(drive).restore(fixture.file) == false)
    #expect(try fixture.stored() == Data("here".utf8))
    #expect(drive.calls.isEmpty)
}

@Test func restoringDownloadsAMissingFile() async throws {
    let fixture = RestoreFixture()
    let bytes = try temporaryCopy("12345")
    defer { try? FileManager.default.removeItem(at: bytes) }
    let md5 = try DriveClient.md5(of: bytes)
    let copy = #"{"id":"a","name":"\#(fixture.file)","size":"5","md5Checksum":"\#(md5)"}"#
    let listing = #"{"files":[\#(copy)]}"#
    let drive = ScriptedDrive([(200, nil, listing), (200, nil, "12345")])

    #expect(try await fixture.restorer(drive).restore(fixture.file))
    #expect(try fixture.stored() == Data("12345".utf8))
    #expect(drive.calls == ["GET", "GET"])
}

@Test func restoringFailsWhenDriveHasNoCopy() async throws {
    let fixture = RestoreFixture()
    let drive = ScriptedDrive([(200, nil, #"{"files":[]}"#)])

    await #expect(throws: RestoreError.notOnDrive(fixture.file)) {
        try await fixture.restorer(drive).restore(fixture.file)
    }
    #expect(!FileManager.default.fileExists(atPath: try fixture.media.url(for: fixture.file).path))
}

private func temporaryCopy(_ text: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-restore-\(UUID().uuidString)")
    try Data(text.utf8).write(to: url)
    return url
}
