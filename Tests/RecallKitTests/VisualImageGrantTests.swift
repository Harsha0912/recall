import Foundation
import RecallKit
import Testing

struct VisualImageGrantTests {
    @Test func oldRegistrationStaysReviewOnlyUntilExplicitlyChanged() throws {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = UUID()
        let file = directory.appendingPathComponent("visual-codex.json")
        let old = Data(#"{"kind":"codex","id":"\#(id.uuidString)","created":123.0}"#.utf8)
        try old.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let store = VisualRegistrations(dataDirectory: directory)
        let entry = try store.register(.codex, now: .now)
        #expect(entry.id == id)
        #expect(entry.fullAccess == nil)
        #expect(try Data(contentsOf: file) == old)
        let grant = VisualImageGrant(team: "TEAMID1234", identifier: "codex")
        try store.setFullAccess(grant, for: entry)
        let enabled = try store.register(.codex, now: .now)
        #expect(enabled.id == id)
        #expect(enabled.fullAccess == grant)
        #expect(throws: AISetupError.self) { try store.setFullAccess(grant, for: entry) }
        try store.setFullAccess(nil, for: enabled)
        #expect(try store.registration(for: .codex) == entry)
        try store.revoke(.codex)
        let current = try store.register(.codex, now: .now)
        #expect(current.id != id)
        #expect(throws: AISetupError.self) { try store.setFullAccess(grant, for: entry) }
        #expect(try store.registration(for: .codex) == current)
    }
}
