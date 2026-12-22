import ArgumentParser
import Foundation
import Testing

@testable import RecallCLI

@Test(arguments: ["", "-wal", "-shm"])
func deleteReportsAnUpgradeCopyWithoutThePrimaryDatabase(_ suffix: String) throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? files.removeItem(at: directory) }
    let command = try DeleteCommand.parse(["--last", "5m", "--yes", "--data-dir", directory.path])

    try command.run()
    #expect(!files.fileExists(atPath: directory.path))
    try files.createDirectory(at: directory, withIntermediateDirectories: false)
    try command.run()

    let name = "recall.db-backup-20270113-080000" + suffix
    let marker = Data([1, 7, 5])
    let copy = directory.appendingPathComponent(name)
    try marker.write(to: copy)
    #expect(throws: ExitCode.failure) { try command.run() }
    #expect(try files.contentsOfDirectory(atPath: directory.path) == [name])
    #expect(try Data(contentsOf: copy) == marker)
}
