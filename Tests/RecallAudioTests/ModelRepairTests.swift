import Foundation
import RecallStorage
import Testing
import os

@testable import RecallAudio

private struct Stopped: Error {}

private final class Shelf: Sendable {
    struct State {
        var downloads = 0
        var checks = 0
        var partsPerDownload = 2
        var checkFails = false
        var free: Int64? = ModelRepair.room
        var now = Date()
    }

    static let parts: Set<String> = ["Decoder.mlmodelc", "vocabulary.json"]

    let models: URL
    let state = OSAllocatedUnfairLock(initialState: State())

    var folder: URL { models.appendingPathComponent("speech", isDirectory: true) }
    var work: URL { models.appendingPathComponent(ModelRepair.workName, isDirectory: true) }
    var copy: URL { work.appendingPathComponent("speech", isDirectory: true) }

    init() throws {
        models = FileManager.default.temporaryDirectory
            .appendingPathComponent("repair-\(UUID().uuidString)", isDirectory: true)
        for part in Self.parts { try Self.write("damaged", part, in: folder) }
        try Self.write("another app's", "EncoderInt4.mlmodelc", in: folder)
    }

    deinit { try? FileManager.default.removeItem(at: models) }

    static func write(_ text: String, _ part: String, in folder: URL) throws {
        var file = folder.appendingPathComponent(part)
        if part.hasSuffix(".mlmodelc") { file.appendPathComponent("weights") }
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(text.utf8).write(to: file)
    }

    static func text(_ part: String, in folder: URL) -> String? {
        var file = folder.appendingPathComponent(part)
        if part.hasSuffix(".mlmodelc") { file.appendPathComponent("weights") }
        return try? String(contentsOf: file, encoding: .utf8)
    }

    func texts() -> [String?] { Self.parts.sorted().map { Self.text($0, in: folder) } }

    func repair() -> ModelRepair {
        ModelRepair(
            folder: folder,
            parts: Self.parts,
            isWhole: { folder in Self.parts.allSatisfy { Self.text($0, in: folder) != nil } },
            download: { folder in
                let count = self.state.withLock {
                    $0.downloads += 1
                    return $0.partsPerDownload
                }
                let missing = Self.parts.sorted().filter { Self.text($0, in: folder) == nil }
                for part in missing.prefix(count) { try Self.write("new", part, in: folder) }
                if missing.count > count { throw Stopped() }
            },
            check: { _ in
                let fails = self.state.withLock {
                    $0.checks += 1
                    return $0.checkFails
                }
                if fails { throw Stopped() }
            },
            freeSpace: { _ in self.state.withLock { $0.free } },
            now: { self.state.withLock { $0.now } }
        )
    }
}

@Suite struct ModelRepairTests {
    private let shelf: Shelf
    private let damaged: [String?] = ["damaged", "damaged"]
    private let new: [String?] = ["new", "new"]

    init() throws { shelf = try Shelf() }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test func aNewCopyTakesOnlyThePlaceOfRecallsOwnParts() async throws {
        try await shelf.repair().run()
        #expect(shelf.texts() == new)
        #expect(Shelf.text("EncoderInt4.mlmodelc", in: shelf.folder) == "another app's")
        #expect(!exists(shelf.work))
    }

    @Test func aMissingPartIsPutThereToo() async throws {
        try FileManager.default.removeItem(
            at: shelf.folder.appendingPathComponent("Decoder.mlmodelc")
        )
        try await shelf.repair().run()
        #expect(shelf.texts() == new)
    }

    @Test func aStoppedDownloadGoesOnWhereItStopped() async throws {
        shelf.state.withLock { $0.partsPerDownload = 1 }
        await #expect(throws: Stopped.self) { try await shelf.repair().run() }
        #expect(shelf.texts() == damaged)
        #expect(Shelf.text("Decoder.mlmodelc", in: shelf.copy) == "new")
        try await shelf.repair().run()
        #expect(shelf.texts() == new)
        #expect(shelf.state.withLock { $0.downloads } == 2)
    }

    @Test func whatIsAlreadyDownloadedCountsAsRoom() async throws {
        shelf.state.withLock { $0.partsPerDownload = 1 }
        await #expect(throws: Stopped.self) { try await shelf.repair().run() }
        shelf.state.withLock { $0.free = ModelRepair.room - 3 }
        try await shelf.repair().run()
        #expect(shelf.texts() == new)
    }

    @Test func aCopyThatOnlyLooksWholeIsDownloadedToItsEnd() async throws {
        for part in Shelf.parts { try Shelf.write("new", part, in: shelf.copy) }
        try await shelf.repair().run()
        #expect(shelf.state.withLock { $0.downloads } == 1)
        #expect(shelf.texts() == new)
    }

    @Test func aPartThatIsALinkIsReplacedAndItsTargetStays() async throws {
        let part = shelf.folder.appendingPathComponent("Decoder.mlmodelc")
        let target = shelf.folder.appendingPathComponent("Other.mlmodelc")
        try FileManager.default.moveItem(at: part, to: target)
        try FileManager.default.createSymbolicLink(
            atPath: part.path,
            withDestinationPath: "Other.mlmodelc"
        )
        try await shelf.repair().run()
        #expect(shelf.texts() == new)
        #expect(Shelf.text("Other.mlmodelc", in: shelf.folder) == "damaged")
    }

    @Test func aDownloadThatSaysItIsDoneButIsNotChangesNothing() async throws {
        var repair = shelf.repair()
        repair.download = { try Shelf.write("a login page", "vocabulary.json", in: $0) }
        await #expect(throws: ModelRepair.Trouble.incomplete) { try await repair.run() }
        #expect(shelf.texts() == damaged)
        #expect(shelf.state.withLock { $0.checks } == 0)
    }

    @Test func aNewCopyThatDoesNotLoadIsCheckedAgainWithoutAnotherDownload() async throws {
        shelf.state.withLock { $0.checkFails = true }
        for _ in 0..<3 {
            await #expect(throws: Stopped.self) { try await shelf.repair().run() }
        }
        #expect(shelf.texts() == damaged)
        #expect(shelf.state.withLock { $0.downloads } == 1)
        shelf.state.withLock { $0.checkFails = false }
        try await shelf.repair().run()
        #expect(shelf.texts() == new)
        #expect(shelf.state.withLock { $0.downloads } == 1)
    }

    @Test func aCopyOlderThanADayIsDownloadedAgain() async throws {
        shelf.state.withLock { $0.checkFails = true }
        await #expect(throws: Stopped.self) { try await shelf.repair().run() }
        shelf.state.withLock { $0.now += ModelRepair.copyLifetime - 60 }
        await #expect(throws: Stopped.self) { try await shelf.repair().run() }
        #expect(shelf.state.withLock { $0.downloads } == 1)
        #expect(exists(shelf.copy))
        shelf.state.withLock { $0.now += 3600 }
        await #expect(throws: Stopped.self) { try await shelf.repair().run() }
        #expect(shelf.state.withLock { $0.downloads } == 1)
        await #expect(throws: Stopped.self) { try await shelf.repair().run() }
        #expect(shelf.state.withLock { $0.downloads } == 2)
        #expect(shelf.texts() == damaged)
    }

    @Test func anOldCopyThatLoadsIsUsed() async throws {
        shelf.state.withLock { $0.checkFails = true }
        await #expect(throws: Stopped.self) { try await shelf.repair().run() }
        shelf.state.withLock {
            $0.now += ModelRepair.copyLifetime * 7
            $0.checkFails = false
        }
        try await shelf.repair().run()
        #expect(shelf.texts() == new)
        #expect(shelf.state.withLock { $0.downloads } == 1)
    }

    @Test func aStoppedDownloadIsKeptHoweverLongItTakes() async throws {
        shelf.state.withLock { $0.partsPerDownload = 1 }
        await #expect(throws: Stopped.self) { try await shelf.repair().run() }
        shelf.state.withLock { $0.now += ModelRepair.copyLifetime * 7 }
        try await shelf.repair().run()
        #expect(shelf.texts() == new)
    }

    @Test func aStoppedDownloadAfterAStoppedSwapIsFinishedToo() async throws {
        try Shelf.write("new", "vocabulary.json", in: shelf.copy)
        try Shelf.write("", "finished", in: shelf.work)
        var repair = shelf.repair()
        repair.download = { folder in
            try Shelf.write("only looks whole", "Decoder.mlmodelc", in: folder)
            throw Stopped()
        }
        await #expect(throws: Stopped.self) { try await repair.run() }
        repair.download = { try Shelf.write("new", "Decoder.mlmodelc", in: $0) }
        try await repair.run()
        #expect(shelf.texts() == new)
    }

    @Test(arguments: [ModelRepair.room - 1, nil])
    func withoutRoomNothingIsDownloaded(free: Int64?) async throws {
        shelf.state.withLock { $0.free = free }
        await #expect(throws: ModelRepair.Trouble.noRoom) { try await shelf.repair().run() }
        #expect(shelf.state.withLock { $0.downloads } == 0)
        #expect(shelf.texts() == damaged)
        #expect(!exists(shelf.work))
    }

    @Test func onlyOneRecallRepairsAtATime() async throws {
        let other = try #require(try ProcessLock.speechModel.take(in: shelf.models))
        try Shelf.write("half", "Decoder.mlmodelc", in: shelf.copy)
        await #expect(throws: ModelRepair.Trouble.busy) { try await shelf.repair().run() }
        shelf.repair().tidy()
        #expect(Shelf.text("Decoder.mlmodelc", in: shelf.copy) == "half")
        #expect(shelf.state.withLock { $0.downloads } == 0)
        other.release()
        try await shelf.repair().run()
        #expect(shelf.state.withLock { $0.downloads } == 1)
    }

    @Test func aRepairThatEndedBetweenTwoPartsIsFinishedLater() async throws {
        try Shelf.write("new", "Decoder.mlmodelc", in: shelf.folder)
        try Shelf.write("damaged", "moving.mlmodelc", in: shelf.work)
        try FileManager.default.moveItem(
            at: shelf.work.appendingPathComponent("moving.mlmodelc"),
            to: shelf.work.appendingPathComponent("moving")
        )
        try Shelf.write("new", "vocabulary.json", in: shelf.copy)
        try Shelf.write("", "finished", in: shelf.work)
        try await shelf.repair().run()
        #expect(shelf.texts() == new)
        #expect(!exists(shelf.work))
    }

    @Test func aPartThatCannotBeMovedKeepsBothCopies() async throws {
        let locked = [FileAttributeKey.posixPermissions: 0o500]
        let open = [FileAttributeKey.posixPermissions: 0o700]
        try FileManager.default.setAttributes(locked, ofItemAtPath: shelf.folder.path)
        defer {
            try? FileManager.default.setAttributes(open, ofItemAtPath: shelf.folder.path)
        }
        await #expect(throws: POSIXError.self) { try await shelf.repair().run() }
        #expect(shelf.texts() == damaged)
        #expect(Shelf.text("Decoder.mlmodelc", in: shelf.copy) == "new")
        try FileManager.default.setAttributes(open, ofItemAtPath: shelf.folder.path)
        try await shelf.repair().run()
        #expect(shelf.texts() == new)
        #expect(shelf.state.withLock { $0.downloads } == 1)
    }

    @Test func aModelBehindALinkIsRepairedWhereItReallyIs() async throws {
        let real = shelf.models.appendingPathComponent("elsewhere/speech", isDirectory: true)
        try FileManager.default.createDirectory(
            at: real.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.moveItem(at: shelf.folder, to: real)
        try FileManager.default.createSymbolicLink(at: shelf.folder, withDestinationURL: real)
        try await shelf.repair().run()
        #expect(shelf.texts() == new)
        #expect(
            try FileManager.default.destinationOfSymbolicLink(atPath: shelf.folder.path)
                == real.path
        )
    }

    @Test func aLeftoverCopyGoesOnceTheModelLoads() throws {
        shelf.repair().tidy()
        #expect(!exists(shelf.models.appendingPathComponent(ProcessLock.speechModel.fileName)))
        try Shelf.write("half", "Decoder.mlmodelc", in: shelf.copy)
        shelf.repair().tidy()
        #expect(!exists(shelf.work))
        #expect(shelf.texts() == damaged)
    }
}
