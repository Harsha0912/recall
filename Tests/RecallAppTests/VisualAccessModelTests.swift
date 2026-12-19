import Foundation
import RecallKit
import Testing

@testable import RecallApp
@testable import RecallServer

@MainActor
private final class Ended {
    var ids: [UUID] = []
    var changed: [UUID] = []
    var connections: [VisualRecipient] = []
    var issues: [UUID: VisualLookupIssue] = [:]

    @discardableResult
    func connect(_ registration: VisualRegistration, host: String = "com.example.host") -> UUID {
        let id = UUID()
        let launcher = VisualCodeIdentity(team: "TEAMID1234", identifier: host)
        connections.append(
            VisualRecipient(
                client: VisualClient(kind: registration.kind.rawValue, launcher: launcher),
                registration: registration.id,
                session: id
            )
        )
        return id
    }
}

@MainActor
private func makeModel(
    _ ended: Ended,
    recall: URL = URL(fileURLWithPath: "/Applications/Recall.app/Contents/MacOS/recall")
) throws -> (
    VisualAccessModel, VisualRegistrations, URL
) {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("recall-access-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let store = VisualRegistrations(dataDirectory: root)
    let model = VisualAccessModel(
        connections: { ended.connections },
        registrations: store,
        recall: recall,
        permissionChanged: { ended.changed.append($0) },
        endSession: { id in
            ended.ids.append(id)
            ended.connections.removeAll { $0.session == id }
        },
        lookupIssues: { ended.issues }
    )
    return (model, store, root)
}

@MainActor
@Test func imageLookupHintsAppearOnlyForTheAffectedConnectedSession() throws {
    let ended = Ended()
    let (model, _, root) = try makeModel(ended)
    defer { try? FileManager.default.removeItem(at: root) }
    model.showSetup(.t3)
    let registration = try #require(model.registered[.t3])
    let session = ended.connect(registration)
    let other = ended.connect(registration)
    ended.issues = [session: .unverified, UUID(): .noMatch]
    model.refresh()
    #expect(model.imageHints.count == 1)
    #expect(model.imageHints[session]?.contains("Steady Video Sampling") == true)
    #expect(model.imageHints[other] == nil)
    ended.issues = [session: .otherDisplay]
    model.refresh()
    #expect(model.imageHints[session]?.contains("display") == true)
    let connected = try #require(model.sessions.first { $0.id == session })
    model.end(connected)
    #expect(model.imageHints.isEmpty)
}

@MainActor
@Test func visualSetupShowsTheEntryAndRemovalEndsSessions() throws {
    let ended = Ended()
    let (model, store, root) = try makeModel(ended)
    defer { try? FileManager.default.removeItem(at: root) }
    model.refresh()
    #expect(model.registered.isEmpty)

    model.showSetup(.t3)
    let registration = try #require(model.registered[.t3])
    #expect(model.setup?.kind == .t3)
    #expect(model.setup?.text.contains(registration.id.uuidString) == true)
    #expect(model.setup?.text.contains("mcp-visual") == true)

    let id = ended.connect(registration)
    model.refresh()
    #expect(model.sessions.map(\.id) == [id])
    #expect(model.sessions.first?.hostLabel == "com.example.host (TEAMID1234)")
    #expect(model.registered[.t3]?.fullAccess == nil)

    model.remove(.t3)
    #expect(ended.ids == [id])
    #expect(model.registered[.t3] == nil)
    #expect(model.setup == nil)
    #expect(model.sessions.isEmpty)
    #expect(store.owner(of: registration.id) == nil)
}

@MainActor
@Test func codexSetupShowsTheQuotedConnectCommandWithoutRegistering() throws {
    let ended = Ended()
    let (model, _, root) = try makeModel(ended)
    defer { try? FileManager.default.removeItem(at: root) }

    model.showSetup(.codex)

    #expect(model.setup?.kind == .codex)
    #expect(
        model.setup?.text
            == "'/Applications/Recall.app/Contents/MacOS/recall' connect --client codex "
            + "--visual --data-dir '\(root.path)'"
    )
    #expect(model.registered[.codex] == nil)
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    #expect(model.message == nil)

    let heading = VisualAccessModel.setupHeading(.codex)
    #expect(heading.contains("Codex"))
    #expect(heading.contains("text tools"))
    #expect(heading.contains("transcripts"))
    #expect(heading.contains("full image access"))
    #expect(!heading.contains("Claude"))
    #expect(heading != VisualAccessModel.setupHeading(.claudeCode))

    let cli = VisualRegistrations(dataDirectory: root)
    let registration = try cli.register(.codex, now: .now)
    model.closeSetup()
    #expect(model.setup == nil)
    #expect(model.registered[.codex]?.id == registration.id)
}

@MainActor
@Test func codexSetupQuotesAnAwkwardRecallPath() throws {
    let ended = Ended()
    let recall = URL(fileURLWithPath: "/Apps/It's Recall.app/Contents/MacOS/recall")
    let (model, _, root) = try makeModel(ended, recall: recall)
    defer { try? FileManager.default.removeItem(at: root) }

    model.showSetup(.codex)

    let text = try #require(model.setup?.text)
    #expect(text.hasPrefix(#"'/Apps/It'\''s Recall.app/Contents/MacOS/recall' connect "#))
    #expect(!text.contains("claude"))
}

@MainActor
@Test func fullAccessAppliesToOnlyTheChosenRegistrationAndLauncher() throws {
    let ended = Ended()
    let (model, store, root) = try makeModel(ended)
    defer { try? FileManager.default.removeItem(at: root) }
    let codex = try store.register(.codex, now: Date())
    let t3 = try store.register(.t3, now: Date())
    let id = ended.connect(codex, host: "codex")
    ended.connect(t3)
    model.refresh()
    let connected = try #require(model.sessions.first(where: { $0.id == id }))
    model.allowFullAccess(connected)
    let saved = try #require(try store.registration(for: .codex))
    #expect(saved.fullAccess?.identifier == "codex")
    #expect(saved.fullAccess?.team == "TEAMID1234")
    #expect(model.registered[.codex] == saved)
    #expect(ended.changed == [codex.id])
    #expect(try store.registration(for: .t3) == t3)
    model.remove(.codex)
    #expect(ended.ids == [id])
    #expect(model.message?.contains("codex mcp remove recall-visual") == true)
    #expect(store.owner(of: codex.id) == nil)
    #expect(store.owner(of: t3.id) == .t3)
    #expect(try store.register(.codex, now: Date()).fullAccess == nil)
}

@MainActor
@Test func aDisconnectedOrUnreadableSessionCannotGrantFutureAccess() throws {
    let ended = Ended()
    let (model, store, root) = try makeModel(ended)
    defer { try? FileManager.default.removeItem(at: root) }
    let registration = try store.register(.claudeCode, now: .now)
    let id = ended.connect(registration)
    model.refresh()
    let old = try #require(model.sessions.first)
    model.end(old)
    model.allowFullAccess(old)
    #expect(ended.ids == [id])
    #expect(model.sessions.isEmpty)
    ended.connect(registration, host: "bad\nlabel")
    model.refresh()
    model.allowFullAccess(try #require(model.sessions.first))
    #expect(try store.registration(for: .claudeCode)?.fullAccess == nil)
    #expect(ended.changed.isEmpty)
}

@MainActor
@Test func fullAccessCanBeRemovedWhileDisconnected() throws {
    let ended = Ended()
    let (model, store, root) = try makeModel(ended)
    defer { try? FileManager.default.removeItem(at: root) }
    let entry = try store.register(.codex, now: .now)
    ended.connect(entry, host: "codex")
    model.refresh()
    let session = try #require(model.sessions.first)
    model.allowFullAccess(session)
    model.end(session)
    let saved = try #require(model.registered[.codex])
    #expect(saved.fullAccess != nil)
    model.stopFullAccess(saved)
    #expect(try store.registration(for: .codex)?.fullAccess == nil)
    #expect(ended.changed == [entry.id, entry.id])
}
