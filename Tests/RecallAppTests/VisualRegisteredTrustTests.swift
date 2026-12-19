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

    @Test func aRegisteredSessionStartsInReviewAndFullAccessIsScopedToItsLauncher() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = VisualRegistrations(dataDirectory: directory)
        let trust = VisualRegisteredTrust(relay: nil, registrations: store)
        for kind in VisualClientKind.allCases {
            let saved = try store.register(kind, now: .now)
            let first = recipient(kind: kind.rawValue, registration: saved.id)
            #expect(trust.permission(for: first) == .review)
            let grant = VisualImageGrant(team: "TEAMID1234", identifier: "com.example.client")
            try store.setFullAccess(grant, for: saved)
            let reopened = VisualRegisteredTrust(
                relay: nil,
                registrations: VisualRegistrations(dataDirectory: directory)
            )
            #expect(reopened.permission(for: first) == .full(grant.id))
            let second = recipient(kind: kind.rawValue, registration: saved.id)
            #expect(first.session != second.session)
            #expect(reopened.permission(for: second) == .full(grant.id))
            #expect(
                trust.permission(for: recipient(kind: kind.rawValue, registration: UUID())) == nil
            )
            #expect(trust.permission(for: recipient(kind: "other", registration: saved.id)) == nil)
            #expect(
                trust.permission(
                    for: recipient(kind: kind.rawValue, registration: saved.id, team: "OTHERTEAM1")
                ) == nil
            )
            #expect(
                trust.permission(
                    for: recipient(kind: kind.rawValue, registration: saved.id, team: "")
                ) == nil
            )
            let other = VisualRecipient(
                client: VisualClient(
                    kind: kind.rawValue,
                    launcher: VisualCodeIdentity(team: grant.team, identifier: "com.example.other")
                ),
                registration: saved.id,
                session: first.session
            )
            #expect(trust.permission(for: other) == nil)
            try store.revoke(kind)
            #expect(reopened.permission(for: first) == nil)
            let replacement = try store.register(kind, now: .now)
            #expect(replacement.fullAccess == nil)
            #expect(reopened.permission(for: first) == nil)
        }
    }

    @Test func aDifferentRegistrationCannotBorrowTheSameLaunchersGrant() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = VisualRegistrations(dataDirectory: directory)
        let codex = try store.register(.codex, now: .now)
        let t3 = try store.register(.t3, now: .now)
        let grant = VisualImageGrant(team: "TEAMID1234", identifier: "com.example.client")
        try store.setFullAccess(grant, for: codex)
        let trust = VisualRegisteredTrust(relay: nil, registrations: store)
        #expect(trust.permission(for: recipient(kind: "t3", registration: t3.id)) == .review)
        #expect(trust.permission(for: recipient(kind: "codex", registration: t3.id)) == nil)
        #expect(trust.permission(for: recipient(kind: "t3", registration: codex.id)) == nil)
    }
}
