import Darwin
import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private func makeHistory() throws -> (folder: URL, database: RecallDatabase, file: URL) {
    let folder = try makeTemporaryFolder("read-ahead")
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    try database.inTransaction {
        for index in 0..<1_500 {
            try database.moments.insert(
                makeMoment(
                    "row \(index) " + String(repeating: "\(index * 7_919) ", count: 400),
                    at: 1_800_000_000 + Double(index)
                )
            )
        }
    }
    _ = try database.purgeDeletedContent(textDeleted: false)
    return (folder, database, folder.appendingPathComponent(RecallDatabase.fileName))
}

private func size(_ file: URL) throws -> Int64 {
    let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    return (attributes[.size] as? NSNumber)?.int64Value ?? 0
}

private func anotherProcessSeesTheLock(on file: URL) throws -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = [
        "-I", "-c",
        """
        import fcntl, sys
        with open(sys.argv[1], "r+b") as file:
            try:
                fcntl.lockf(file, fcntl.LOCK_EX | fcntl.LOCK_NB, 510, 0x40000002)
                print("free")
            except OSError:
                print("held")
        """,
        file.path,
    ]
    let output = Pipe()
    process.standardOutput = output
    try process.run()
    let said = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: said, as: UTF8.self) == "held\n"
}

@Test func aColdHistoryIsReadToItsEnd() throws {
    let (folder, database, file) = try makeHistory()
    defer { try? FileManager.default.removeItem(at: folder) }
    let bytes = try size(file)

    #expect(bytes > 3 * Int64(ReadAhead.blockBytes))
    #expect(ReadAhead.run(file, isCold: { _ in true }) == bytes)
    #expect(try database.moments.count() == 1_500)
}

@Test func aHistoryAlreadyInMemoryIsLeftAlone() throws {
    let (folder, _, file) = try makeHistory()
    defer { try? FileManager.default.removeItem(at: folder) }

    #expect(ReadAhead.run(file, isCold: { _ in false }) == 0)
    let fast = Duration.microseconds(2)
    let slow = Duration.microseconds(90)
    let few = Array(repeating: slow, count: ReadAhead.slowProbes - 1)
    #expect(!ReadAhead.looksCold(few + Array(repeating: fast, count: 25)))
    #expect(ReadAhead.looksCold(few + [slow] + Array(repeating: fast, count: 24)))
}

@Test func aHistoryTooBigForTheMacIsNotReadAhead() throws {
    let (folder, _, file) = try makeHistory()
    defer { try? FileManager.default.removeItem(at: folder) }
    let bytes = UInt64(try size(file))

    let short = bytes * ReadAhead.memoryShare - 1
    #expect(ReadAhead.run(file, memory: short, isCold: { _ in true }) == 0)
    #expect(ReadAhead.run(file, memory: short + 1, isCold: { _ in true }) == Int64(bytes))
}

@Test func aMissingOrEmptyHistoryIsNotReadOrCreated() throws {
    let folder = try makeTemporaryFolder("read-ahead-missing")
    defer { try? FileManager.default.removeItem(at: folder) }
    let missing = folder.appendingPathComponent(RecallDatabase.fileName)

    #expect(ReadAhead.run(missing, isCold: { _ in true }) == 0)
    #expect(!FileManager.default.fileExists(atPath: missing.path))
    FileManager.default.createFile(atPath: missing.path, contents: nil)
    #expect(ReadAhead.run(missing, isCold: { _ in true }) == 0)
}

@Test func readingAheadKeepsTheDatabaseLocked() throws {
    let (folder, database, file) = try makeHistory()
    defer { try? FileManager.default.removeItem(at: folder) }
    #expect(try database.moments.count() == 1_500)
    #expect(try anotherProcessSeesTheLock(on: file))

    try database.inTransaction {
        try database.moments.insert(makeMoment("saved meanwhile", at: 1_900_000_000))
        #expect(ReadAhead.run(file, isCold: { _ in true }) > 0)
    }

    #expect(try anotherProcessSeesTheLock(on: file))
    #expect(try database.moments.search("meanwhile").count == 1)
    close(open(file.path, O_RDONLY))
    #expect(try !anotherProcessSeesTheLock(on: file), "the check must notice a lost lock")
}

@Test func onlyOneReadAheadRunsAtATimeAndThenRests() {
    let ahead = ReadAhead()
    let start = ContinuousClock.now

    #expect(ahead.begin(now: start))
    #expect(!ahead.begin(now: start + .seconds(600)))
    ahead.end(now: start)
    #expect(!ahead.begin(now: start + ReadAhead.rest - .seconds(1)))
    #expect(ahead.begin(now: start + ReadAhead.rest))
}
