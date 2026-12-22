import Foundation
import Testing

@testable import RecallKit

private func folder() throws -> URL {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("recall-visual-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    return root
}

@Test func visualRegistrationIsExplicitStableAndSeparatePerClient() throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = VisualRegistrations(dataDirectory: root)
    let date = Date(timeIntervalSince1970: 1_800_000_000)

    #expect(try store.registration(for: .t3) == nil)
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)

    let t3 = try store.register(.t3, now: date)
    let again = try store.register(.t3, now: date.addingTimeInterval(60))
    let claude = try store.register(.claudeCode, now: date)

    #expect(again == t3)
    #expect(claude.id != t3.id)
    #expect(store.owner(of: t3.id) == .t3)
    #expect(store.owner(of: claude.id) == .claudeCode)
    #expect(store.owner(of: UUID()) == nil)
    #expect(
        Set(try FileManager.default.contentsOfDirectory(atPath: root.path))
            == ["visual-t3.json", "visual-claude-code.json"]
    )
    let mode =
        try FileManager.default.attributesOfItem(
            atPath: root.appendingPathComponent("visual-t3.json").path
        )[.posixPermissions] as? Int
    #expect(mode == 0o600)
}

@Test func codexRegistrationIsSeparateFromTheOtherClients() throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = VisualRegistrations(dataDirectory: root)
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let t3 = try store.register(.t3, now: date)
    let claude = try store.register(.claudeCode, now: date)
    let codex = try store.register(.codex, now: date)

    #expect(Set([t3.id, claude.id, codex.id]).count == 3)
    #expect(try store.register(.codex, now: date.addingTimeInterval(60)) == codex)
    #expect(store.owner(of: codex.id) == .codex)
    let file = root.appendingPathComponent("visual-codex.json")
    #expect(FileManager.default.fileExists(atPath: file.path))
    #expect(store.recordConnection(registration: codex.id, at: date) == .codex)
    #expect(store.lastConnection(for: .t3) == nil)

    #expect(try store.revoke(.codex) == codex)
    #expect(store.owner(of: codex.id) == nil)
    #expect(store.lastConnection(for: .codex) == nil)
    #expect(store.owner(of: t3.id) == .t3)
    #expect(store.owner(of: claude.id) == .claudeCode)

    #expect(try store.revoke(.t3) == t3)
    let fresh = try store.register(.codex, now: date)
    #expect(fresh.id != codex.id)
    #expect(store.owner(of: claude.id) == .claudeCode)
}

@Test func codexConnectCommandQuotesBothPathsForTheShell() throws {
    let recall = URL(fileURLWithPath: "/Apps/It's $HOME `id`; Recall.app/Contents/MacOS/recall")
    let data = URL(fileURLWithPath: "/Volumes/a b/'$(x)'/Data/../Data")
    let command = VisualLaunch.codexConnectCommand(recall: recall, dataDirectory: data)
    let shell = Process()
    let output = Pipe()
    shell.executableURL = URL(fileURLWithPath: "/bin/sh")
    shell.arguments = ["-c", "set -- " + command + #"; printf '%s\n' "$@""#]
    shell.standardOutput = output
    try shell.run()
    let printed = String(
        decoding: output.fileHandleForReading.readDataToEndOfFile(),
        as: UTF8.self
    )
    shell.waitUntilExit()

    #expect(shell.terminationStatus == 0)
    #expect(
        printed.split(separator: "\n").map(String.init) == [
            recall.path, "connect", "--client", "codex", "--visual", "--data-dir",
            "/Volumes/a b/'$(x)'/Data",
        ]
    )
}

@Test func visualReceiptBelongsOnlyToTheCurrentRegistrationOwner() throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = VisualRegistrations(dataDirectory: root)
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let t3 = try store.register(.t3, now: date)
    _ = try store.register(.claudeCode, now: date)

    #expect(store.recordConnection(registration: UUID(), at: date) == nil)
    #expect(store.recordConnection(registration: t3.id, at: date) == .t3)
    #expect(store.lastConnection(for: .t3) == date)
    #expect(store.lastConnection(for: .claudeCode) == nil)

    #expect(try store.revoke(.t3) == t3)
    #expect(store.owner(of: t3.id) == nil)
    #expect(store.lastConnection(for: .t3) == nil)
    #expect(store.recordConnection(registration: t3.id, at: date) == nil)
    #expect(try store.revoke(.t3) == nil)

    let fresh = try store.register(.t3, now: date)
    #expect(fresh.id != t3.id)
    #expect(store.owner(of: t3.id) == nil)
}

@Test func visualOwnerRefusesAMismatchedOrDuplicatedFile() throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = VisualRegistrations(dataDirectory: root)
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let t3 = try store.register(.t3, now: date)
    let bytes = try Data(contentsOf: root.appendingPathComponent("visual-t3.json"))
    try bytes.write(to: root.appendingPathComponent("visual-claude-code.json"))

    #expect(throws: AISetupError.self) { try store.registration(for: .claudeCode) }
    #expect(store.owner(of: t3.id) == .t3)

    let copy = VisualRegistration(kind: .claudeCode, id: t3.id, created: date)
    try JSONEncoder().encode(copy).write(to: root.appendingPathComponent("visual-claude-code.json"))
    #expect(store.owner(of: t3.id) == nil)

    try Data("not json".utf8).write(to: root.appendingPathComponent("visual-claude-code.json"))
    #expect(throws: AISetupError.self) { try store.registration(for: .claudeCode) }
    #expect(try store.revoke(.claudeCode) == nil)
    #expect(
        !FileManager.default.fileExists(
            atPath: root.appendingPathComponent("visual-claude-code.json").path
        )
    )
}

@Test func visualRegistrationLeavesAIAppFilesAlone() throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let existing = Data("\"00000000-0000-0000-0000-000000000001\"".utf8)
    let owner = root.appendingPathComponent("mcp-claudeDesktop.json")
    try existing.write(to: owner)
    let store = VisualRegistrations(dataDirectory: root)

    let t3 = try store.register(.t3, now: Date())
    try store.revoke(.t3)

    #expect(try Data(contentsOf: owner) == existing)
    #expect(
        store.owner(of: UUID(uuidString: "00000000-0000-0000-0000-000000000001") ?? t3.id) == nil
    )
}

@Test func visualLaunchNamesTheRelayAndASelectorOnly() throws {
    let registration = VisualRegistration(
        kind: .t3,
        id: try #require(UUID(uuidString: "6F1C1D52-6A4B-4C1E-9E5B-2E8F2B1F7A10")),
        created: Date(timeIntervalSince1970: 0)
    )
    let launch = VisualLaunch(
        recall: URL(fileURLWithPath: "/Applications/Recall.app/Contents/MacOS/recall"),
        dataDirectory: URL(fileURLWithPath: "/Users/a/Data/../Data"),
        registration: registration
    )

    #expect(launch.command == "/Applications/Recall.app/Contents/MacOS/recall")
    #expect(
        launch.arguments == [
            "mcp-visual", "--data-dir", "/Users/a/Data",
            "--registration", "6F1C1D52-6A4B-4C1E-9E5B-2E8F2B1F7A10",
        ]
    )
    let entry = try #require(
        try JSONSerialization.jsonObject(with: Data(launch.t3Entry.utf8)) as? [String: Any]
    )
    #expect(entry["command"] as? String == launch.command)
    #expect(entry["args"] as? [String] == launch.arguments)
    #expect((entry["env"] as? [String: String])?.isEmpty == true)
    #expect(
        launch.claudeArguments == [
            "mcp", "add", "--scope", "user", "recall-visual", "--", launch.command,
        ] + launch.arguments
    )
    #expect(launch.claudeCommand.hasPrefix("claude mcp add --scope user recall-visual -- "))
    #expect(!launch.claudeCommand.contains("recall mcp"))
}
