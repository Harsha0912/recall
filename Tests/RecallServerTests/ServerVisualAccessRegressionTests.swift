import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallServer

private struct AccessGate {
    let registration = UUID()
    let now = ContinuousClock.now
    let gate: VisualGate

    init(requests: Int = 6) {
        var limits = VisualLimits()
        limits.requests = requests
        let now = now
        gate = VisualGate(
            trust: TestTrust(owners: [registration: "t3"]),
            origin: TestOrigin(),
            locked: { false },
            limits: limits,
            clock: { now }
        )
    }

    func connect() throws -> VisualConnection {
        try gate.attest(
            VisualFixture.evidence(registration: registration, observedAt: now)
        ).get()
    }
}

@Test func endingASessionRemovesItsConnectionWithoutADisconnect() throws {
    let access = AccessGate()
    let ended = try access.connect()
    let kept = try access.connect()
    #expect(access.gate.isRegistered(ended))

    access.gate.revoke(session: ended.recipient.session)

    #expect(!access.gate.isRegistered(ended))
    #expect(access.gate.reserve(on: ended) == nil)
    #expect(access.gate.sessions == [kept.recipient])
    #expect(access.gate.reserve(on: kept) != nil)
}

@Test func asksThatFindNoPictureCountTowardTheLimit() throws {
    let access = AccessGate(requests: 2)
    let connection = try access.connect()
    for _ in 0..<2 {
        let reservation = try #require(access.gate.reserve(on: connection))
        access.gate.noCandidates(for: reservation, issue: .noMatch)
    }

    #expect(access.gate.reserve(on: connection) == nil)
    let other = try access.connect()
    #expect(access.gate.reserve(on: other) != nil)
}

extension MCPVisualEvidenceTests {
    @Test(arguments: [true, false])
    func aPictureHiddenOrDeletedWhileItsPreviewOpensIsWithheld(deleted: Bool) async throws {
        let fixture = try await VisualFixture.make()
        defer { fixture.remove() }
        let id = try #require(fixture.frames.first?.id)
        let before = await fixture.queries().visualPreview(frameID: id, origin: fixture.origin)
        #expect(throws: Never.self) { try before.get() }
        let folder = fixture.folder
        let database = fixture.database
        let opens = fixture.opens

        let result = await fixture.queries {
            opens.add()
            do {
                if deleted {
                    _ = try database.deleteRecords(from: .distantPast, to: .distantFuture)
                } else {
                    try VisualFixture.configure(
                        #"{"claudeHiddenBundleIDs":["example.sketch"]}"#,
                        in: folder
                    )
                }
            } catch {
                Issue.record(error)
            }
        }.visualPreview(frameID: id, origin: fixture.origin)

        #expect(opens.value == 1)
        #expect(result == .failure(deleted ? .deleted : .hidden))
    }
}
