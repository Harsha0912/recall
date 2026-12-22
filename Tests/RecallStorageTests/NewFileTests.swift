import Foundation
import Testing
import os

@testable import RecallStorage

private let refusing = NewFile.Calls(renameIfFree: refused, link: refused)

private let refused: @Sendable (String, String) -> Int32 = { _, _ in
    errno = ENOTSUP
    return -1
}

private struct Shelf {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-new-file-\(UUID().uuidString)")
    var target: URL { folder.appendingPathComponent("saved") }

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    func file(_ text: String) throws -> URL {
        let url = folder.appendingPathComponent(".\(UUID().uuidString).partial")
        try Data(text.utf8).write(to: url)
        return url
    }

    func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

@Test func aDriveWithoutSafeRenamesStillGetsTheWholeFile() throws {
    let shelf = try Shelf()
    defer { shelf.remove() }
    try NewFile.place(try shelf.file("whole"), at: shelf.target, in: shelf.folder, calls: refusing)
    #expect(try String(contentsOf: shelf.target, encoding: .utf8) == "whole")
    #expect(try shelf.names() == [ProcessLock.newFile.fileName, "saved"])
}

@Test(arguments: ["file", "folder", "broken link"])
func aTakenNameIsNeverReplacedOnSuchADrive(kind: String) throws {
    let shelf = try Shelf()
    defer { shelf.remove() }
    let files = FileManager.default
    switch kind {
    case "file": try Data("first".utf8).write(to: shelf.target)
    case "folder": try files.createDirectory(at: shelf.target, withIntermediateDirectories: false)
    default:
        try files.createSymbolicLink(
            at: shelf.target,
            withDestinationURL: shelf.folder.appendingPathComponent("missing")
        )
    }
    let before = try files.attributesOfItem(atPath: shelf.target.path)[.systemFileNumber] as? Int
    let second = try shelf.file("second")
    let error = #expect(throws: POSIXError.self) {
        try NewFile.place(second, at: shelf.target, in: shelf.folder, calls: refusing)
    }
    #expect(error?.code == .EEXIST)
    let after = try files.attributesOfItem(atPath: shelf.target.path)[.systemFileNumber] as? Int
    #expect(after == before)
    #expect(try String(contentsOf: second, encoding: .utf8) == "second")
}

@Test(arguments: ["rename", "flush"])
func aFailureLeavesNothingUnderTheFinalName(step: String) throws {
    let shelf = try Shelf()
    defer { shelf.remove() }
    let file = try shelf.file("kept")
    var calls = refusing
    if step == "rename" {
        calls.renameIfFree = { _, _ in
            errno = EIO
            return -1
        }
    } else {
        calls.flush = { _ in
            errno = EIO
            return -1
        }
    }
    let error = #expect(throws: POSIXError.self) {
        try NewFile.place(file, at: shelf.target, in: shelf.folder, calls: calls)
    }
    #expect(error?.code == .EIO)
    #expect(!FileManager.default.fileExists(atPath: shelf.target.path))
    #expect(try String(contentsOf: file, encoding: .utf8) == "kept")
}

@Test(arguments: [false, true])
func aDriveWithHardLinksNeedsNoLock(taken: Bool) throws {
    let shelf = try Shelf()
    defer { shelf.remove() }
    if taken { try Data("first".utf8).write(to: shelf.target) }
    let file = try shelf.file("second")
    let calls = NewFile.Calls(renameIfFree: refused)
    if taken {
        let error = #expect(throws: POSIXError.self) {
            try NewFile.place(file, at: shelf.target, in: shelf.folder, calls: calls)
        }
        #expect(error?.code == .EEXIST)
    } else {
        try NewFile.place(file, at: shelf.target, in: shelf.folder, calls: calls)
        #expect(try shelf.names() == ["saved"])
    }
    #expect(try String(contentsOf: shelf.target, encoding: .utf8) == (taken ? "first" : "second"))
}

@Test func aStuckLockGivesUpWithoutTouchingTheName() throws {
    let shelf = try Shelf()
    defer { shelf.remove() }
    let file = try shelf.file("waiting")
    try ProcessLock.newFile.held(in: shelf.folder) {
        #expect(throws: StorageError.self) {
            try NewFile.place(
                file,
                at: shelf.target,
                in: shelf.folder,
                calls: refusing,
                timeout: 0.1
            )
        }
    }
    #expect(!FileManager.default.fileExists(atPath: shelf.target.path))
    try NewFile.place(file, at: shelf.target, in: shelf.folder, calls: refusing)
    #expect(try String(contentsOf: shelf.target, encoding: .utf8) == "waiting")
}

@Test func anOrdinaryDriveNeedsNeitherFlushNorLock() throws {
    let shelf = try Shelf()
    defer { shelf.remove() }
    let file = try shelf.file("first")
    let calls = NewFile.Calls(flush: { _ in
        errno = EIO
        return -1
    })
    try NewFile.place(file, at: shelf.target, in: shelf.folder, calls: calls)
    try NewFile.replace(shelf.target, with: shelf.file("second"), in: shelf.folder)
    #expect(try String(contentsOf: shelf.target, encoding: .utf8) == "second")
    #expect(try shelf.names() == ["saved"])
}

@Test func onlyOneOfManySaversWinsAName() throws {
    let shelf = try Shelf()
    defer { shelf.remove() }
    let files = try (0..<8).map { try shelf.file("saver \($0)") }
    let (target, folder) = (shelf.target, shelf.folder)
    let calls = NewFile.Calls(renameIfFree: refused, link: refused, flush: { _ in 0 })
    let winners = OSAllocatedUnfairLock(initialState: [Int]())
    DispatchQueue.concurrentPerform(iterations: files.count) { index in
        guard (try? NewFile.place(files[index], at: target, in: folder, calls: calls)) != nil
        else { return }
        winners.withLock { $0.append(index) }
    }
    let won = winners.withLock { $0 }
    #expect(won.count == 1)
    let winner = try #require(won.first)
    #expect(try String(contentsOf: target, encoding: .utf8) == "saver \(winner)")
}

@Test func hiddenCompanionFilesAreNotUnsavedRecordings() {
    let file = "media/audio/2026-12-22/\(UUID().uuidString).m4a.enc"
    let note = PendingMediaRows.sidecarPath(for: file)
    let url = URL(fileURLWithPath: note)
    let companion = url.deletingLastPathComponent().path + "/._" + url.lastPathComponent
    #expect(PendingMediaRows.isSidecar(note))
    #expect(!PendingMediaRows.isSidecar(companion))
}
