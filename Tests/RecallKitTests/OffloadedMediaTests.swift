import Foundation
import RecallStorage
import Testing

@testable import RecallKit

private actor Restores {
    private(set) var files: [String] = []

    func add(_ file: String) { files.append(file) }
}

private struct OffloadFixture {
    let media = MediaFolder(
        dataDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-offloaded-tests-\(UUID().uuidString)")
    )
    let file = "media/audio/2026-12-01/clip.m4a.enc"
    let restores = Restores()

    func offloaded(delay: Duration = .zero) -> OffloadedMedia {
        let media = media
        let restores = restores
        return OffloadedMedia(mediaFolder: media) { file in
            await restores.add(file)
            try await Task.sleep(for: delay)
            let url = try media.url(for: file)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data("from drive".utf8).write(to: url)
        }
    }

    func exists() throws -> Bool {
        FileManager.default.fileExists(atPath: try media.url(for: file).path)
    }

    func clean() {
        try? FileManager.default.removeItem(at: media.dataDirectory)
    }
}

@Test func openingRestoresAMissingFileAndReadsIt() async throws {
    let fixture = OffloadFixture()
    defer { fixture.clean() }

    try await fixture.offloaded().ensure(fixture.file) { true }

    let url = try fixture.media.url(for: fixture.file)
    #expect(try Data(contentsOf: url) == Data("from drive".utf8))
    #expect(await fixture.restores.files == [fixture.file])
}

@Test func aRowDeletedDuringTheRestoreWins() async throws {
    let fixture = OffloadFixture()
    defer { fixture.clean() }

    await #expect(throws: CocoaError.self) {
        try await fixture.offloaded().ensure(fixture.file) { false }
    }

    #expect(await fixture.restores.files == [fixture.file])
    #expect(try !fixture.exists())
}

@Test func nothingIsRestoredWhenTheFileIsHere() async throws {
    let fixture = OffloadFixture()
    defer { fixture.clean() }
    let url = try fixture.media.url(for: fixture.file)
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try Data("here".utf8).write(to: url)

    try await fixture.offloaded().ensure(fixture.file) { false }

    #expect(await fixture.restores.files.isEmpty)
    #expect(try Data(contentsOf: url) == Data("here".utf8))
}

@Test func twoOpensOfTheSameFileRestoreItOnce() async throws {
    let fixture = OffloadFixture()
    defer { fixture.clean() }
    let offloaded = fixture.offloaded(delay: .milliseconds(200))

    async let first: Void = offloaded.ensure(fixture.file) { true }
    async let second: Void = offloaded.ensure(fixture.file) { true }
    _ = try await (first, second)

    #expect(await fixture.restores.files == [fixture.file])
    #expect(try fixture.exists())
}

@Test func aFetchThatFindsNoFileIsNotTakenForADeletion() async throws {
    let fixture = OffloadFixture()
    defer { fixture.clean() }
    let offloaded = OffloadedMedia(mediaFolder: fixture.media) { _ in
        throw CocoaError(.fileNoSuchFile)
    }
    let missing = await #expect(throws: CocoaError.self) {
        try await offloaded.ensure(fixture.file) { true }
    }
    #expect(missing?.code == .fileReadNoSuchFile)
    let gone = await #expect(throws: CocoaError.self) {
        try await offloaded.ensure(fixture.file) { false }
    }
    #expect(gone?.code == .fileNoSuchFile)
    let deleted = await #expect(throws: CocoaError.self) {
        try await fixture.offloaded().ensure(fixture.file) { false }
    }
    #expect(deleted?.code == .fileNoSuchFile)
}
