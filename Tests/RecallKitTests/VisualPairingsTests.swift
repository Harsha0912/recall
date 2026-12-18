import Foundation
import Testing

@testable import RecallKit

private final class TestTime: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_800_000_000)
    private var codes: [String] = []
    private(set) var changes = 0

    var date: Date { lock.withLock { value } }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { value = value.addingTimeInterval(seconds) }
    }

    func queue(_ next: [String]) {
        lock.withLock { codes += next }
    }

    func nextCode() -> String {
        lock.withLock { codes.isEmpty ? VisualPairings.randomCode() : codes.removeFirst() }
    }

    func changed() {
        lock.withLock { changes += 1 }
    }
}

private struct Fixture {
    let root: URL
    let store: VisualRegistrations
    let clock: TestTime
    let pairings: VisualPairings
    let t3: VisualRegistration
    let claude: VisualRegistration
    let host: VisualHost

    init() throws {
        host = try #require(VisualHost(team: "TEAMID1234", identifier: "com.example.host"))
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("recall-pair-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let clock = TestTime()
        let store = VisualRegistrations(dataDirectory: root)
        self.clock = clock
        self.store = store
        t3 = try store.register(.t3, now: clock.date)
        claude = try store.register(.claudeCode, now: clock.date)
        pairings = VisualPairings(
            registrations: store,
            now: { clock.date },
            code: { clock.nextCode() },
            onChange: { clock.changed() }
        )
    }

    func request(_ session: UUID, _ registration: VisualRegistration) throws -> VisualPairingRequest
    {
        pairings.request(
            session: session,
            kind: registration.kind,
            registration: registration.id,
            host: host
        )
    }

    func isPaired(_ session: UUID, _ kind: VisualClientKind, _ registration: VisualRegistration)
        -> Bool
    {
        pairings.isPaired(session: session, kind: kind, registration: registration.id, host: host)
    }
}

@Test func visualHostNeedsATeamAndAnIdentifier() {
    #expect(VisualHost(team: "", identifier: "com.example.host") == nil)
    #expect(VisualHost(team: "TEAMID1234", identifier: "") == nil)
    #expect(VisualHost(team: "TEAMID1234", identifier: "com.example.host") != nil)
}

@Test func onlyTheTypedCodePairsItsOwnSession() throws {
    let fixture = try Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    fixture.clock.queue(["ABCDEFGH", "JKMNPQRS"])
    let mine = UUID()
    let other = UUID()

    let first = try fixture.request(mine, fixture.t3)
    let second = try fixture.request(other, fixture.t3)
    #expect(first == .pending(code: "ABCD-EFGH", until: fixture.clock.date.addingTimeInterval(120)))
    #expect(
        second == .pending(code: "JKMN-PQRS", until: fixture.clock.date.addingTimeInterval(120))
    )
    #expect(try fixture.request(mine, fixture.t3) == first)
    #expect(!fixture.isPaired(mine, .t3, fixture.t3))

    guard case .paired(let session) = fixture.pairings.pair(code: " abcd efgh ") else {
        Issue.record("expected a pairing")
        return
    }
    #expect(session.id == mine)
    #expect(fixture.isPaired(mine, .t3, fixture.t3))
    #expect(!fixture.isPaired(other, .t3, fixture.t3))
    #expect(
        !fixture.isPaired(mine, .claudeCode, fixture.t3)
    )
    #expect(!fixture.isPaired(mine, .t3, fixture.claude))
    #expect(try fixture.request(mine, fixture.t3) == .paired)
    #expect(fixture.pairings.pair(code: "ABCD-EFGH") == .noMatch)
    let stranger = try #require(VisualHost(team: "OTHERTEAM1", identifier: "com.example.host"))
    #expect(
        !fixture.pairings.isPaired(
            session: mine,
            kind: .t3,
            registration: fixture.t3.id,
            host: stranger
        )
    )
    #expect(fixture.isPaired(mine, .t3, fixture.t3))
}

@Test func aRegistrationRevokedWhilePendingCannotBePaired() throws {
    let fixture = try Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    fixture.clock.queue(["ABCDEFGH"])
    let session = UUID()
    _ = try fixture.request(session, fixture.t3)
    try fixture.store.revoke(.t3)

    #expect(fixture.pairings.pair(code: "ABCDEFGH") == .noMatch)
    #expect(fixture.pairings.sessions.isEmpty)
    #expect(!fixture.isPaired(session, .t3, fixture.t3))
}

@Test func aSessionCannotChangeItsClientRegistrationOrHost() throws {
    let fixture = try Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let session = UUID()
    _ = try fixture.request(session, fixture.t3)

    #expect(try fixture.request(session, fixture.claude) == .refused)
    let other = try #require(VisualHost(team: "OTHERTEAM1", identifier: "com.example.host"))
    #expect(
        fixture.pairings.request(
            session: session,
            kind: .t3,
            registration: fixture.t3.id,
            host: other
        ) == .refused
    )
    #expect(
        fixture.pairings.request(
            session: UUID(),
            kind: .claudeCode,
            registration: fixture.t3.id,
            host: other
        ) == .refused
    )
}

@Test func codesExpireAndPendingSessionsAreBounded() throws {
    let fixture = try Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    fixture.clock.queue(["ABCDEFGH"])
    let first = UUID()
    _ = try fixture.request(first, fixture.t3)
    fixture.clock.advance(120)

    #expect(fixture.pairings.pair(code: "ABCDEFGH") == .noMatch)
    #expect(fixture.pairings.sessions.isEmpty)
    guard case .pending(let renewed, _) = try fixture.request(first, fixture.t3) else {
        Issue.record("expected a new code")
        return
    }
    #expect(renewed != "ABCD-EFGH")

    for _ in 0..<3 { _ = try fixture.request(UUID(), fixture.t3) }
    #expect(try fixture.request(UUID(), fixture.t3) == .refused)
    #expect(fixture.pairings.sessions.count == VisualPairings.maximumPending)
}

@Test func repeatedWrongCodesClearEveryPendingSession() throws {
    let fixture = try Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    fixture.clock.queue(["ABCDEFGH"])
    _ = try fixture.request(UUID(), fixture.t3)

    for _ in 0..<(VisualPairings.maximumMisses - 1) {
        #expect(fixture.pairings.pair(code: "ZZZZZZZZ") == .noMatch)
    }
    #expect(fixture.pairings.sessions.count == 1)
    #expect(fixture.pairings.pair(code: "ZZZZZZZZ") == .noMatch)
    #expect(fixture.pairings.sessions.isEmpty)
    #expect(fixture.pairings.pair(code: "ABCDEFGH") == .noMatch)
}

@Test func codesAreRandomUniqueAndUnambiguous() throws {
    let fixture = try Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let samples = (0..<200).map { _ in VisualPairings.randomCode() }
    #expect(Set(samples).count == samples.count)
    #expect(samples.allSatisfy { VisualPairings.isCode($0) })
    #expect(samples.allSatisfy { !$0.contains(where: "01ILOU".contains) })

    fixture.clock.queue(["ABCDEFGH", "ABCDEFGH", "bad", "JKMNPQRS"])
    _ = try fixture.request(UUID(), fixture.t3)
    #expect(
        try fixture.request(UUID(), fixture.t3)
            == .pending(code: "JKMN-PQRS", until: fixture.clock.date.addingTimeInterval(120))
    )
}

@Test func revokingEndsSessionsAndARemovedRegistrationEndsPairing() throws {
    let fixture = try Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    fixture.clock.queue(["ABCDEFGH", "JKMNPQRS", "STVWXYZ2"])
    let t3 = UUID()
    let claude = UUID()
    let lone = UUID()
    _ = try fixture.request(t3, fixture.t3)
    _ = try fixture.request(claude, fixture.claude)
    _ = fixture.pairings.pair(code: "ABCDEFGH")
    _ = fixture.pairings.pair(code: "JKMNPQRS")

    fixture.pairings.end(session: claude)
    #expect(
        !fixture.isPaired(claude, .claudeCode, fixture.claude)
    )
    #expect(fixture.isPaired(t3, .t3, fixture.t3))

    try fixture.store.revoke(.t3)
    #expect(!fixture.isPaired(t3, .t3, fixture.t3))
    #expect(fixture.pairings.sessions.isEmpty)
    #expect(try fixture.request(UUID(), fixture.t3) == .refused)

    _ = try fixture.request(lone, fixture.claude)
    let before = fixture.clock.changes
    fixture.pairings.endAll()
    #expect(fixture.pairings.sessions.isEmpty)
    #expect(fixture.clock.changes == before + 1)
    fixture.pairings.endAll()
    #expect(fixture.clock.changes == before + 1)
}
