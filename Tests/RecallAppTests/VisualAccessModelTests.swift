import Foundation
import RecallKit
import Testing

@testable import RecallApp

@MainActor
private final class Ended {
    var ids: [UUID] = []
}

@MainActor
private func makeModel(_ ended: Ended) throws -> (
    VisualAccessModel, VisualPairings, VisualRegistrations, URL
) {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("recall-access-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let store = VisualRegistrations(dataDirectory: root)
    let pairings = VisualPairings(registrations: store)
    let model = VisualAccessModel(
        pairings: pairings,
        registrations: store,
        recall: URL(fileURLWithPath: "/Applications/Recall.app/Contents/MacOS/recall"),
        endSession: { ended.ids.append($0) }
    )
    return (model, pairings, store, root)
}

@MainActor
@Test func visualSetupShowsTheEntryAndRemovalEndsSessions() throws {
    let ended = Ended()
    let (model, pairings, store, root) = try makeModel(ended)
    defer { try? FileManager.default.removeItem(at: root) }
    model.refresh()
    #expect(model.registered.isEmpty)

    model.register(.t3)
    let registration = try #require(model.registered[.t3])
    #expect(model.setup?.kind == .t3)
    #expect(model.setup?.text.contains(registration.id.uuidString) == true)
    #expect(model.setup?.text.contains("mcp-visual") == true)

    let host = try #require(VisualHost(team: "TEAMID1234", identifier: "com.example.host"))
    let session = UUID()
    guard
        case .pending(let code, _) = pairings.request(
            session: session,
            kind: .t3,
            registration: registration.id,
            host: host
        )
    else {
        Issue.record("expected a code")
        return
    }
    #expect(model.sessions.isEmpty)
    model.code = code.lowercased()
    model.pair()
    #expect(
        pairings.isPaired(session: session, kind: .t3, registration: registration.id, host: host)
    )
    model.refresh()
    #expect(model.sessions.map(\.id) == [session])
    #expect(!model.sessions[0].hostLabel.contains(code))
    #expect(!model.sessions[0].stateLabel.contains(code))

    #expect(model.code.isEmpty)
    #expect(model.message == "Paired this T3 Code session only.")

    model.remove(.t3)
    #expect(ended.ids == [session])
    #expect(model.registered[.t3] == nil)
    #expect(model.setup == nil)
    #expect(model.sessions.isEmpty)
    #expect(store.owner(of: registration.id) == nil)
}

@MainActor
@Test func visualPairingRefusesAWrongOrIncompleteCode() throws {
    let ended = Ended()
    let (model, pairings, store, root) = try makeModel(ended)
    defer { try? FileManager.default.removeItem(at: root) }
    let registration = try store.register(.claudeCode, now: Date())
    let host = try #require(VisualHost(team: "TEAMID1234", identifier: "com.example.host"))
    let session = UUID()
    _ = pairings.request(
        session: session,
        kind: .claudeCode,
        registration: registration.id,
        host: host
    )
    model.refresh()

    model.code = "ABCD"
    #expect(!model.canPair)
    model.code = "ZZZZ-ZZZZ"
    model.pair()
    #expect(model.message?.hasPrefix("No waiting session") == true)
    #expect(
        !pairings.isPaired(
            session: session,
            kind: .claudeCode,
            registration: registration.id,
            host: host
        )
    )

    model.end(model.sessions[0])
    #expect(model.sessions.isEmpty)
    #expect(ended.ids == [session])
}
