import Darwin
import Foundation
import Testing

@testable import RecallKit

private final class LeftProcess {
    let folder: URL
    let program: URL
    let child: Int32
    private let helper = Process()
    private let input = Pipe()

    init(_ command: String = "start-itself") throws {
        let made = FileManager.default.temporaryDirectory
            .appendingPathComponent("left-link-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        let real = try #require(realpath(made.path, nil))
        defer { free(real) }
        folder = URL(fileURLWithPath: String(cString: real), isDirectory: true)
        let products = try productsFolder()
        program = folder.appendingPathComponent("Tailscale")
        try FileManager.default.copyItem(
            at: products.appendingPathComponent("RecallTestHelper"),
            to: program
        )
        try FileManager.default.copyItem(
            at: products.appendingPathComponent("SQLCipher.framework"),
            to: folder.appendingPathComponent("SQLCipher.framework")
        )
        let output = Pipe()
        helper.executableURL = program
        helper.arguments = [command]
        helper.standardInput = input
        helper.standardOutput = output
        try helper.run()
        let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        child = try #require(Int32(line.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    deinit {
        try? input.fileHandleForWriting.close()
        helper.waitUntilExit()
        try? FileManager.default.removeItem(at: folder)
    }

    var record: URL { RemoteLinkLeftover.file(in: folder) }

    var runs: Bool { UpdateProcessProbe.inspect(child).start != nil }

    func leftover(_ program: URL? = nil, patience: TimeInterval = 30) -> RemoteLinkLeftover {
        RemoteLinkLeftover(
            file: record,
            program: (program ?? self.program).path,
            patience: patience,
            forcedPatience: 30
        )
    }

    func killParent() throws {
        kill(helper.processIdentifier, SIGKILL)
        helper.waitUntilExit()
        for _ in 0..<3_000 where UpdateProcessProbe.parent(of: child) != 1 { usleep(10_000) }
        try #require(UpdateProcessProbe.parent(of: child) == 1)
    }

    func save(_ record: RemoteLinkLeftover.Record, mode: Int = 0o600) throws {
        try? FileManager.default.removeItem(at: self.record)
        try #require(
            FileManager.default.createFile(
                atPath: self.record.path,
                contents: JSONEncoder().encode(record),
                attributes: [.posixPermissions: mode]
            )
        )
    }

    func saved() throws -> RemoteLinkLeftover.Record {
        try JSONDecoder().decode(RemoteLinkLeftover.Record.self, from: Data(contentsOf: record))
    }

    var hasRecord: Bool { FileManager.default.fileExists(atPath: record.path) }
}

@Suite struct RemoteLinkLeftoverTests {
    @Test func aCommandLeftBehindIsEnded() throws {
        let left = try LeftProcess()
        try left.leftover().note(left.child)
        try left.killParent()

        #expect(left.runs)
        #expect(left.leftover().end() == .ended)
        #expect(!left.runs)
        #expect(!left.hasRecord)
        #expect(left.leftover().end() == .nothing)
    }

    @Test func aCommandThatIgnoresTheFirstRequestIsEnded() throws {
        let left = try LeftProcess("start-itself-stubborn")
        try left.leftover().note(left.child)
        try left.killParent()

        #expect(left.leftover(patience: 1).end() == .ended)
        #expect(!left.runs)
    }

    @Test func aCommandWhoseLinkStillRunsIsLeftAlone() throws {
        let left = try LeftProcess()
        try left.leftover().note(left.child)

        #expect(left.leftover().end() == .inUse)
        #expect(left.runs)
        #expect(left.hasRecord)
    }

    @Test func aCommandNobodyNotedIsLeftAlone() throws {
        let left = try LeftProcess()
        try left.killParent()

        #expect(left.leftover().end() == .nothing)
        #expect(left.runs)
    }

    @Test func anotherProcessWithTheSameNumberIsLeftAlone() throws {
        let left = try LeftProcess()
        try left.leftover().note(left.child)
        try left.killParent()
        let noted = try left.saved()
        try left.save(
            .init(
                pid: noted.pid,
                start: noted.start.addingTimeInterval(-0.001),
                program: noted.program
            )
        )

        #expect(left.leftover().end() == .nothing)
        #expect(left.runs)
        #expect(!left.hasRecord)
    }

    @Test func anotherProgramIsLeftAlone() throws {
        let left = try LeftProcess()
        try left.leftover().note(left.child)
        try left.killParent()

        #expect(left.leftover(URL(fileURLWithPath: "/usr/bin/true")).end() == .unsure)
        let noted = try left.saved()
        try left.save(.init(pid: noted.pid, start: noted.start, program: "/usr/bin/true"))
        #expect(left.leftover(URL(fileURLWithPath: "/usr/bin/true")).end() == .unsure)
        #expect(left.runs)
        #expect(left.hasRecord)
    }

    @Test func aRecordThatCannotBeTrustedEndsNothing() throws {
        let left = try LeftProcess()
        try left.leftover().note(left.child)
        try left.killParent()
        let noted = try left.saved()

        try left.save(noted, mode: 0o644)
        #expect(left.leftover().end() == .unsure)
        let other = left.folder.appendingPathComponent("other.json")
        try left.save(noted)
        try FileManager.default.moveItem(at: left.record, to: other)
        try FileManager.default.createSymbolicLink(at: left.record, withDestinationURL: other)
        #expect(left.leftover().end() == .unsure)
        try FileManager.default.removeItem(at: left.record)
        try Data("{".utf8).write(to: left.record)
        chmod(left.record.path, 0o600)
        #expect(left.leftover().end() == .unsure)
        #expect(left.runs)

        try left.save(noted)
        #expect(left.leftover().end() == .ended)
    }

    @Test func aFinishedCommandOnlyLosesItsOwnRecord() throws {
        let left = try LeftProcess()
        try left.leftover().note(left.child)
        left.leftover().forget(left.child + 1)
        #expect(left.hasRecord)
        left.leftover().forget(left.child)
        #expect(!left.hasRecord)
        #expect(left.runs)
    }

    @Test func aCommandIsOnlyNotedWithItsOwnProgramAndAWritableFolder() throws {
        let left = try LeftProcess()
        #expect(throws: (any Error).self) {
            try left.leftover(URL(fileURLWithPath: "/usr/bin/true")).note(left.child)
        }
        chmod(left.folder.path, 0o500)
        defer { chmod(left.folder.path, 0o700) }
        #expect(throws: (any Error).self) { try left.leftover().note(left.child) }
        #expect(!left.hasRecord)
    }

    @Test func laterVersionsLookForTheSameFile() {
        #expect(RemoteLinkLeftover.fileName == "remote-link.json")
    }
}
