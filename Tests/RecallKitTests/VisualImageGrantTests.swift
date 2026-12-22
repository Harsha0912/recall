import Darwin
import Foundation
import RecallKit
import Testing

struct VisualImageGrantTests {
    @Test func competingWritersCannotChangeALockedRegistration() throws {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = VisualRegistrations(dataDirectory: directory)
        let cli = VisualRegistrations(dataDirectory: directory)
        #expect(try cli.revoke(.codex) == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        let entry = try cli.register(.codex, now: .now)
        let grant = VisualImageGrant(team: "TEAMID1234", identifier: "codex")
        do {
            let physical = try #require(realpath(directory.path, nil))
            defer { free(physical) }
            let fd = open(physical, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            try #require(fd >= 0)
            defer { close(fd) }
            try #require(flock(fd, LOCK_EX | LOCK_NB) == 0)
            defer { flock(fd, LOCK_UN) }
            #expect(throws: AISetupError.changed) { try settings.setFullAccess(grant, for: entry) }
            #expect(throws: AISetupError.changed) { try cli.revoke(.codex) }
            #expect(throws: AISetupError.changed) { try cli.register(.t3, now: .now) }
            #expect(settings.recordConnection(registration: entry.id, at: .now) == nil)
            #expect(try cli.registration(for: .codex) == entry)
            #expect(try cli.registration(for: .t3) == nil)
            #expect(cli.lastConnection(for: .codex) == nil)
        }
        #expect(try cli.revoke(.codex) == entry)
        #expect(throws: AISetupError.changed) { try settings.setFullAccess(grant, for: entry) }
        #expect(try cli.registration(for: .codex) == nil)
        let replacement = try cli.register(.codex, now: .now)
        #expect(replacement.id != entry.id)
        #expect(throws: AISetupError.changed) { try settings.setFullAccess(grant, for: entry) }
        #expect(try cli.registration(for: .codex) == replacement)
        try settings.setFullAccess(grant, for: replacement)
        #expect(try cli.revoke(.codex)?.fullAccess == grant)
        #expect(try settings.registration(for: .codex) == nil)
    }

    @Test func registrationRefusesToCreateADirectoryThroughASymlink() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        let target = root.appendingPathComponent("target")
        let link = root.appendingPathComponent("link")
        try manager.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        try manager.createSymbolicLink(at: link, withDestinationURL: target)
        let store = VisualRegistrations(dataDirectory: link.appendingPathComponent("missing"))
        #expect(throws: AISetupError.unsafe) { try store.register(.codex, now: .now) }
        #expect(try manager.contentsOfDirectory(atPath: target.path).isEmpty)
    }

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
