import Foundation
import RecallKit
import Testing
import os

@testable import RecallApp
@testable import RecallServer

struct VisualRegisteredTrustTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-visual-trust-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func recipient(
        kind: String,
        registration: UUID,
        team: String = "TEAMID1234",
        session: UUID = UUID()
    ) -> VisualRecipient {
        VisualRecipient(
            client: VisualClient(
                kind: kind,
                launcher: VisualCodeIdentity(team: team, identifier: "com.example.client")
            ),
            registration: registration,
            session: session
        )
    }

    @Test func pairingBindsOneSessionOfTheRegisteredKindAndEndsWithIt() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registrations = VisualRegistrations(dataDirectory: directory)
        let registered = try registrations.register(.t3, now: Date())
        let pairings = VisualPairings(registrations: registrations)
        let trust = VisualRegisteredTrust(
            relay: nil,
            registrations: registrations,
            pairings: pairings,
            isLocked: { false }
        )
        #expect(trust.owner(of: registered.id) == VisualClientKind.t3.rawValue)
        #expect(trust.owner(of: UUID()) == nil)

        let asking = recipient(kind: VisualClientKind.t3.rawValue, registration: registered.id)
        guard case .pending(let code, _) = trust.pair(asking) else {
            Issue.record("expected a pairing code")
            return
        }
        #expect(trust.isPaired(asking) == false)
        guard case .paired = pairings.pair(code: code) else {
            Issue.record("the shown code did not pair")
            return
        }
        #expect(trust.isPaired(asking))
        #expect(trust.pair(asking) == .paired)

        let other = recipient(kind: VisualClientKind.t3.rawValue, registration: registered.id)
        #expect(trust.isPaired(other) == false)

        trust.end(session: asking.session)
        #expect(trust.isPaired(asking) == false)
    }

    @Test func aCodexRecipientPairsOnlyWithTheCodexRegistration() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registrations = VisualRegistrations(dataDirectory: directory)
        let codex = try registrations.register(.codex, now: Date())
        let t3 = try registrations.register(.t3, now: Date())
        let pairings = VisualPairings(registrations: registrations)
        let trust = VisualRegisteredTrust(
            relay: nil,
            registrations: registrations,
            pairings: pairings,
            isLocked: { false }
        )
        #expect(trust.owner(of: codex.id) == "codex")
        #expect(trust.pair(recipient(kind: "codex", registration: t3.id)) == .refused)
        #expect(trust.pair(recipient(kind: "t3", registration: codex.id)) == .refused)

        let asking = recipient(kind: "codex", registration: codex.id)
        guard case .pending(let code, _) = trust.pair(asking) else {
            Issue.record("expected a pairing code")
            return
        }
        guard case .paired(let session) = pairings.pair(code: code) else {
            Issue.record("the shown code did not pair")
            return
        }
        #expect(session.kind == .codex)
        #expect(trust.isPaired(asking))

        try registrations.revoke(.codex)
        #expect(trust.owner(of: codex.id) == nil)
        #expect(trust.isPaired(asking) == false)
    }

    @Test func theSheetGetsTheCodeThatWasIssuedOnlyWhileThatSessionIsPaired() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registrations = VisualRegistrations(dataDirectory: directory)
        let registered = try registrations.register(.t3, now: Date())
        let pairings = VisualPairings(registrations: registrations)
        let trust = VisualRegisteredTrust(
            relay: nil,
            registrations: registrations,
            pairings: pairings,
            isLocked: { false }
        )
        let asking = recipient(kind: VisualClientKind.t3.rawValue, registration: registered.id)
        guard case .pending(let code, _) = trust.pair(asking) else {
            Issue.record("expected a pairing code")
            return
        }
        #expect(code.count == 9)
        #expect(code.split(separator: "-").map(\.count) == [4, 4])
        #expect(code == code.uppercased())
        #expect(trust.pairingCode(of: asking.session) == nil)
        guard case .paired = pairings.pair(code: code.lowercased()) else {
            Issue.record("the shown code did not pair")
            return
        }
        #expect(trust.pairingCode(of: asking.session) == code)
        #expect(trust.pair(asking) == .paired)
        #expect(trust.pairingCode(of: asking.session) == code)
        #expect(trust.pairingCode(of: UUID()) == nil)
        #expect(
            ShareRecipient(
                name: "T3 Code session",
                registration: registered.id,
                pairing: code,
                code: "K7QF"
            ).isReadable
        )
        trust.end(session: asking.session)
        #expect(trust.pairingCode(of: asking.session) == nil)
    }

    @Test func whileLockedNothingPairsAndNoPairingCounts() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registrations = VisualRegistrations(dataDirectory: directory)
        let registered = try registrations.register(.t3, now: Date())
        let pairings = VisualPairings(registrations: registrations)
        let locked = OSAllocatedUnfairLock(initialState: false)
        let trust = VisualRegisteredTrust(
            relay: nil,
            registrations: registrations,
            pairings: pairings,
            isLocked: { locked.withLock { $0 } }
        )
        let asking = recipient(kind: VisualClientKind.t3.rawValue, registration: registered.id)
        guard case .pending(let code, _) = trust.pair(asking),
            case .paired = pairings.pair(code: code)
        else {
            Issue.record("expected an unlocked pairing")
            return
        }
        #expect(trust.isPaired(asking))
        locked.withLock { $0 = true }
        #expect(trust.isPaired(asking) == false)
        #expect(trust.pair(asking) == .refused)
        let fresh = recipient(kind: VisualClientKind.t3.rawValue, registration: registered.id)
        #expect(trust.pair(fresh) == .refused)
        locked.withLock { $0 = false }
        #expect(trust.isPaired(asking))
    }

    @Test func aLockDuringARequestLeavesNoPendingPairing() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registrations = VisualRegistrations(dataDirectory: directory)
        let registered = try registrations.register(.t3, now: Date())
        let pairings = VisualPairings(registrations: registrations)
        let checks = OSAllocatedUnfairLock(initialState: 0)
        let trust = VisualRegisteredTrust(
            relay: nil,
            registrations: registrations,
            pairings: pairings,
            isLocked: {
                checks.withLock { count in
                    count += 1
                    return count > 1
                }
            }
        )
        let asking = recipient(kind: VisualClientKind.t3.rawValue, registration: registered.id)
        #expect(trust.pair(asking) == .refused)
        #expect(checks.withLock { $0 } == 2)
        #expect(pairings.sessions.contains { $0.id == asking.session } == false)
    }

    @Test func unregisteredKindsAndTeamlessLaunchersAreRefused() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registrations = VisualRegistrations(dataDirectory: directory)
        let registered = try registrations.register(.t3, now: Date())
        let trust = VisualRegisteredTrust(
            relay: nil,
            registrations: registrations,
            pairings: VisualPairings(registrations: registrations),
            isLocked: { false }
        )
        #expect(
            trust.pair(recipient(kind: "unknown-client", registration: registered.id)) == .refused
        )
        #expect(
            trust.pair(
                recipient(kind: VisualClientKind.claudeCode.rawValue, registration: registered.id)
            )
                == .refused
        )
        #expect(
            trust.pair(
                recipient(kind: VisualClientKind.t3.rawValue, registration: registered.id, team: "")
            )
                == .refused
        )
        #expect(trust.relay == nil)
    }
}
