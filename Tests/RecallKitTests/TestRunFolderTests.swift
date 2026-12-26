import Foundation
import RecallProcessTestSupport
import RecallTestFolders
import Testing

@Test func testsUseTheFolderOfTheirRun() {
    #expect(FileManager.default.temporaryDirectory == TestRunFolder.url)
    #expect(TestRunFolder.url.lastPathComponent == "recall-test-run-\(getpid())")
    #expect(FileManager.default.fileExists(atPath: TestRunFolder.url.path))
}

@Test func onlyFoldersOfEndedRunsAreRemoved() throws {
    let files = FileManager.default
    let parent = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let ended = parent.appendingPathComponent("recall-test-run-11/data")
    let kept = ["recall-test-run-12", "recall-test-run-", "recall-test-run-11x", "recall-tests-11"]
    try files.createDirectory(at: ended, withIntermediateDirectories: true)
    for name in kept {
        try files.createDirectory(
            at: parent.appendingPathComponent(name),
            withIntermediateDirectories: true
        )
    }

    TestRunFolder.removeEnded(in: parent) { $0 == 11 }

    #expect(try Set(files.contentsOfDirectory(atPath: parent.path)) == Set(kept))
}

@Test func lockedFoldersAreRemovedAndLinksAreNotFollowed() throws {
    let files = FileManager.default
    let parent = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let outside = parent.appendingPathComponent("outside")
    let folder = parent.appendingPathComponent("run")
    let locked = folder.appendingPathComponent("locked")
    try files.createDirectory(at: outside, withIntermediateDirectories: true)
    try files.createDirectory(at: locked, withIntermediateDirectories: true)
    let kept = outside.appendingPathComponent("kept")
    try Data("kept".utf8).write(to: kept)
    let fixed = locked.appendingPathComponent("fixed")
    try Data("fixed".utf8).write(to: fixed)
    try files.createSymbolicLink(
        at: folder.appendingPathComponent("link"),
        withDestinationURL: outside
    )
    try files.setAttributes([.immutable: true], ofItemAtPath: fixed.path)
    try files.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)

    TestRunFolder.remove(folder)

    #expect(!files.fileExists(atPath: folder.path))
    #expect(try String(contentsOf: kept, encoding: .utf8) == "kept")
}

@Test func theFolderOfAnEndedProgramIsRemovedAndOursStays() async throws {
    let files = FileManager.default
    let parent = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let program = try TestProcess(URL(fileURLWithPath: "/usr/bin/true"))
    _ = try await program.finish()
    for id in [program.id, getpid()] {
        try files.createDirectory(
            at: parent.appendingPathComponent("recall-test-run-\(id)"),
            withIntermediateDirectories: true
        )
    }
    TestRunFolder.removeEnded(in: parent)
    #expect(try files.contentsOfDirectory(atPath: parent.path) == ["recall-test-run-\(getpid())"])
}
