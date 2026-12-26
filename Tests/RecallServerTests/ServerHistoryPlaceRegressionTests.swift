import Foundation
import RecallCore
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

private struct SwappedFolder {
    let root = temporaryFolder("recall-place").resolvingSymlinksInPath()
    var folder: URL { root.appendingPathComponent("history") }
    var aside: URL { root.appendingPathComponent("aside") }

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func swap() throws {
        try FileManager.default.moveItem(at: folder, to: aside)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    func files() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

@Test func aStatusIsNeverWrittenIntoAnotherFolderAtTheSamePath() throws {
    let place = try SwappedFolder()
    defer { place.remove() }
    let history = HistoryPlace.folder(try #require(HistoryFileID(path: place.folder.path)))
    try history.replace("status.json", with: Data("{}".utf8), in: place.folder)
    #expect(try place.files() == ["status.json"])

    try place.swap()

    #expect(throws: HistoryMoved.self) {
        try history.replace("status.json", with: Data("{}".utf8), in: place.folder)
    }
    #expect(try place.files().isEmpty)
}

@Test func anAppsSetupReceiptIsNotWrittenIntoAnotherHistory() throws {
    let place = try SwappedFolder()
    defer { place.remove() }
    let registration = UUID()
    let owner = place.folder.appendingPathComponent("mcp-claudeDesktop.json")
    let receipt = place.folder.appendingPathComponent("mcp-claudeDesktop-initialized.json")
    try JSONEncoder().encode(registration).write(to: owner)
    let activity = MCPActivity(dataDirectory: place.folder, registration: registration)
    activity.initialized(client: "claude-ai")
    #expect(FileManager.default.fileExists(atPath: receipt.path))

    try place.swap()
    try JSONEncoder().encode(registration).write(to: owner)
    activity.initialized(client: "claude-ai")

    #expect(try place.files() == ["mcp-claudeDesktop.json"])
}
