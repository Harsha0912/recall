import Darwin
import Foundation
import Testing
import os

@testable import RecallApp
@testable import RecallKit
@testable import RecallServer

private final class Trust: VisualTrust, @unchecked Sendable {
    let relay: VisualCodeIdentity? = VisualCodeIdentity(team: "RELAYTEAM1", identifier: "recall")
    let registration = UUID()
    func owner(of registration: UUID) -> String? {
        registration == self.registration ? "t3" : nil
    }
    func permission(for recipient: VisualRecipient) -> VisualPermission? { .review }
}

private func process(_ pid: Int32, _ version: Int32) -> PeerProcess {
    var token = audit_token_t()
    token.val.5 = UInt32(bitPattern: pid)
    token.val.7 = UInt32(bitPattern: version)
    return PeerProcess(token)
}

private func admission(
    registration: UUID?,
    launcher: PeerLauncher = .signed(
        PeerIdentity(team: "TEAMID1234", identifier: "com.example.client"),
        process(700, 3)
    ),
    relay: PeerIdentity = PeerIdentity(team: "RELAYTEAM1", identifier: "recall")
) -> PeerAdmission {
    PeerAdmission(
        session: UUID(),
        nonce: Data((0..<32).map { _ in UInt8.random(in: 0...255) }),
        observedAt: .now,
        userID: getuid(),
        relay: relay,
        relayProcess: process(701, 4),
        launcher: launcher,
        registration: registration
    )
}

private final class Sockets: VisualPeerSockets, @unchecked Sendable {
    private let lock = NSLock()
    private var alive: Set<UUID> = []
    private var closedSessions: [UUID] = []
    var closed: [UUID] { lock.withLock { closedSessions } }
    func open(_ session: UUID) { lock.withLock { _ = alive.insert(session) } }
    func recheck(session: UUID) -> Bool { lock.withLock { alive.contains(session) } }
    func close(session: UUID) {
        lock.withLock {
            alive.remove(session)
            closedSessions.append(session)
        }
    }
    func closeAll() { lock.withLock { alive.removeAll() } }
    func stop() { closeAll() }
}

struct VisualPeerGlueTests {
    @Test func eachReleaseIsSettledOnceWithTheOutcomeTheRelaySaw() {
        #expect(VisualReleases.outcome(.whole) == .whole)
        #expect(VisualReleases.outcome(.partial) == .partial)
        #expect(VisualReleases.outcome(.none) == .nothing)
        let releases = VisualReleases()
        let ask = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call"}"#.utf8)
        #expect(releases.take(request: ask) == nil)
        let first = UUID()
        let second = UUID()
        releases.expect(request: ask, attempt: first)
        releases.expect(request: ask, attempt: second)
        #expect(releases.take(request: ask)?.attempt == first)
        #expect(releases.take(request: ask)?.attempt == second)
        #expect(releases.take(request: ask) == nil)
    }

    private func imageReply(_ attempt: UUID) throws -> Data {
        let note = try JSONSerialization.data(
            withJSONObject: ["kind": "screen_stills", "request": attempt.uuidString]
        )
        return try JSONSerialization.data(
            withJSONObject: [
                "jsonrpc": "2.0", "id": 1,
                "result": [
                    "content": [
                        ["type": "text", "text": String(decoding: note, as: UTF8.self)],
                        ["type": "image", "data": "AA==", "mimeType": "image/jpeg"],
                    ]
                ],
            ] as [String: Any]
        )
    }

    @Test func aReleaseSettlesTheAttemptItsReplyNamedOnceAndOnlyOnThatSession() async throws {
        let attempt = UUID()
        let reply = try imageReply(attempt)
        #expect(MCPServer.releasedScreenAttempt(in: reply) == attempt)
        let settled = OSAllocatedUnfairLock(initialState: [String]())
        func session() -> VisualPeerSession {
            VisualPeerSession(
                serve: { _ in reply },
                live: { true },
                close: {},
                end: {},
                releases: VisualReleases(),
                settle: { found, outcome in settled.withLock { $0.append("\(found) \(outcome)") } },
                permitsImage: { $0 == attempt }
            )
        }
        let fetch = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call"}"#.utf8)
        let first = session()
        let other = session()
        #expect(await first.handle(fetch) == reply)
        other.released(fetch, .whole)
        #expect(settled.withLock { $0 }.isEmpty)
        first.released(fetch, .whole)
        first.released(fetch, .none)
        #expect(settled.withLock { $0 } == ["\(attempt) whole"])

        let twice = session()
        _ = await twice.handle(fetch)
        _ = await twice.handle(fetch)
        twice.released(fetch, .none)
        twice.released(fetch, .none)
        #expect(
            settled.withLock { $0 } == [
                "\(attempt) whole", "\(attempt) partial", "\(attempt) nothing",
            ]
        )
    }

    @Test func aRealReplyWithoutImagesNamesNoAttempt() async throws {
        let trust = Trust()
        let gate = VisualGate(trust: trust, origin: VisualUnprovenOrigin(), locked: { false })
        let folder = FileManager.default.temporaryDirectory
        let glue = VisualPeerGlue(
            gate: gate,
            serve: { _ in MCPServer(nothingRecordedIn: folder) },
            isLocked: { false }
        )
        let sockets = Sockets()
        glue.attach(sockets)
        let admitted = admission(registration: trust.registration)
        let session = try #require(glue.admit(admitted))
        sockets.open(admitted.session)
        let list = Data(#"{"jsonrpc":"2.0","id":5,"method":"tools/list"}"#.utf8)
        let reply = try #require(await session.handle(list))
        #expect(MCPServer.releasedScreenAttempt(in: reply) == nil)
        session.released(list, .whole)
        session.released(list, .none)
    }

    @Test func revokingCodexInAnotherProcessAlsoEndsTextOnItsOpenRelay() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString
        )
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let registrations = VisualRegistrations(dataDirectory: folder)
        let codex = try registrations.register(.codex, now: .now)
        let t3 = try registrations.register(.t3, now: .now)
        let trust = VisualRegisteredTrust(
            relay: VisualCodeIdentity(team: "RELAYTEAM1", identifier: "recall"),
            registrations: registrations
        )
        let glue = VisualPeerGlue(
            gate: VisualGate(trust: trust, origin: VisualUnprovenOrigin(), locked: { false }),
            serve: { _ in MCPServer(nothingRecordedIn: folder) },
            isLocked: { false }
        )
        let sockets = Sockets()
        glue.attach(sockets)
        let first = admission(registration: codex.id)
        let other = admission(registration: t3.id)
        let session = try #require(glue.admit(first))
        let independent = try #require(glue.admit(other))
        sockets.open(first.session)
        sockets.open(other.session)
        let list = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)
        #expect(await session.handle(list) != nil)
        let cli = VisualRegistrations(dataDirectory: folder)
        try cli.revoke(.codex)
        let fresh = try cli.register(.codex, now: .now)
        #expect(fresh.id != codex.id)
        #expect(await session.handle(list) == nil)
        #expect(sockets.closed == [first.session])
        #expect(glue.admit(admission(registration: codex.id)) == nil)
        #expect(glue.admit(admission(registration: fresh.id)) != nil)
        #expect(await independent.handle(list) != nil)
    }

    @Test func aReplyLosingAccessWhileInFlightIsWithheldAndSettledOnce() async throws {
        let attempt = UUID()
        let image = try imageReply(attempt)
        let text = Data(#"{"jsonrpc":"2.0","id":1,"result":{}}"#.utf8)
        for reply in [text, image] {
            let allowed = OSAllocatedUnfairLock(initialState: true)
            let closed = OSAllocatedUnfairLock(initialState: false)
            let withheld = OSAllocatedUnfairLock(initialState: [UUID]())
            let session = VisualPeerSession(
                serve: { _ in
                    allowed.withLock { $0 = false }
                    return reply
                },
                live: { allowed.withLock { $0 } },
                close: { closed.withLock { $0 = true } },
                end: {},
                releases: VisualReleases(),
                settle: { found, outcome in
                    #expect(outcome == .nothing)
                    withheld.withLock { $0.append(found) }
                }
            )
            let fetch = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call"}"#.utf8)
            #expect(await session.handle(fetch) == nil)
            session.released(fetch, .whole)
            #expect(closed.withLock { $0 })
            #expect(withheld.withLock { $0 } == (reply == image ? [attempt] : []))
        }
    }

    @Test(arguments: [false, true])
    func aChangedHistoryIsExplainedAndItsPictureIsNotSent(duringTheRequest: Bool) async throws {
        let attempt = UUID()
        let image = try imageReply(attempt)
        let explained = Data("moved".utf8)
        let live = OSAllocatedUnfairLock(initialState: duringTheRequest)
        let withheld = OSAllocatedUnfairLock(initialState: [UUID]())
        let session = VisualPeerSession(
            serve: { _ in
                live.withLock { $0 = false }
                return image
            },
            live: { live.withLock { $0 } },
            close: { Issue.record("The explanation could not be sent.") },
            end: {},
            releases: VisualReleases(),
            settle: { found, outcome in
                #expect(outcome == .nothing)
                withheld.withLock { $0.append(found) }
            },
            historyMoved: { _ in explained }
        )
        let fetch = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call"}"#.utf8)
        #expect(await session.handle(fetch) == explained)
        #expect(withheld.withLock { $0 } == (duringTheRequest ? [attempt] : []))
    }

    private func glue(
        _ trust: Trust,
        served: OSAllocatedUnfairLock<Int>,
        locked: OSAllocatedUnfairLock<Bool> = OSAllocatedUnfairLock(initialState: false)
    ) -> VisualPeerGlue {
        let gate = VisualGate(trust: trust, origin: VisualUnprovenOrigin(), locked: { false })
        let folder = FileManager.default.temporaryDirectory
        return VisualPeerGlue(
            gate: gate,
            serve: { _ in
                served.withLock { $0 += 1 }
                return MCPServer(nothingRecordedIn: folder)
            },
            isLocked: { locked.withLock { $0 } }
        )
    }

    @Test func nothingIsAdmittedWhileLocked() {
        let trust = Trust()
        let served = OSAllocatedUnfairLock(initialState: 0)
        let locked = OSAllocatedUnfairLock(initialState: true)
        let glue = glue(trust, served: served, locked: locked)
        glue.attach(Sockets())
        #expect(glue.admit(admission(registration: trust.registration)) == nil)
        #expect(served.withLock { $0 } == 0)
        locked.withLock { $0 = false }
        #expect(glue.admit(admission(registration: trust.registration)) != nil)
        #expect(served.withLock { $0 } == 1)
    }

    @Test(.timeLimit(.minutes(1))) func aSessionAdmittedBeforeALockAnswersNothingAfterIt()
        async throws
    {
        let locked = OSAllocatedUnfairLock(initialState: false)
        let trust = Trust()
        let glue = glue(
            trust,
            served: OSAllocatedUnfairLock(initialState: 0),
            locked: locked
        )
        let sockets = Sockets()
        glue.attach(sockets)
        let admitted = admission(registration: trust.registration)
        let session = try #require(glue.admit(admitted))
        sockets.open(admitted.session)
        let list = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)
        #expect(await session.handle(list) != nil)
        locked.withLock { $0 = true }
        #expect(await session.handle(list) == nil)
        #expect(sockets.closed == [admitted.session])
    }

    @Test func onlyAnAttestedSignedLauncherWithARegistrationGetsASession() {
        let trust = Trust()
        let served = OSAllocatedUnfairLock(initialState: 0)
        let glue = glue(trust, served: served)
        #expect(glue.admit(admission(registration: trust.registration)) == nil)
        glue.attach(Sockets())
        #expect(
            glue.admit(admission(registration: trust.registration, launcher: .unidentified)) == nil
        )
        #expect(glue.admit(admission(registration: nil)) == nil)
        #expect(glue.admit(admission(registration: UUID())) == nil)
        #expect(
            glue.admit(
                admission(
                    registration: trust.registration,
                    relay: PeerIdentity(team: "OTHERTEAM1", identifier: "recall")
                )
            ) == nil
        )
        #expect(served.withLock { $0 } == 0)
        #expect(glue.admit(admission(registration: trust.registration)) != nil)
        #expect(served.withLock { $0 } == 1)
    }

    @Test(.timeLimit(.minutes(1))) func aSessionWithoutALiveSocketAnswersNothingAndCloses()
        async throws
    {
        let trust = Trust()
        let gate = VisualGate(trust: trust, origin: VisualUnprovenOrigin(), locked: { false })
        let glue = VisualPeerGlue(
            gate: gate,
            serve: { _ in MCPServer(nothingRecordedIn: FileManager.default.temporaryDirectory) },
            isLocked: { false }
        )
        let sockets = Sockets()
        glue.attach(sockets)
        let admitted = admission(registration: trust.registration)
        let session = try #require(glue.admit(admitted))
        let list = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)
        #expect(await session.handle(list) == nil)
        #expect(sockets.closed == [admitted.session])
        let firstID = try #require(gate.sessions.first?.session)
        session.ended()
        #expect(gate.sessions.isEmpty)

        let second = admission(registration: trust.registration)
        let live = try #require(glue.admit(second))
        sockets.open(second.session)
        #expect(await live.handle(list) != nil)
        let otherID = try #require(gate.sessions.first?.session)
        #expect(firstID != otherID)
        live.ended()
        #expect(gate.sessions.isEmpty)
        glue.close(session: otherID)
        #expect(sockets.closed == [admitted.session])
    }
}
