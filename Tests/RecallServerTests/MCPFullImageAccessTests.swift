import Foundation
import Testing

@testable import RecallServer

struct MCPFullImageAccessTests {
    @Test(arguments: ["codex", "t3", "claude-code"])
    func theFirstRequestAndANewSessionReturnTheExactImageWithNoInteraction(client: String)
        async throws
    {
        let fixture = try await VisualFixture.make(client: client)
        defer { fixture.remove() }
        fixture.trust.access.update { $0 = .full(UUID()) }
        let expected = try await fixture.preview(fixture.frames[1]).get()
        for _ in 0..<2 {
            let connection = try fixture.connect()
            let server = try fixture.server(on: connection)
            let reply = try await screenImage(server, ["at": fixture.at(2)])
            #expect(!reply.isAwaiting)
            #expect(reply.images == [expected.image])
            #expect(reply.note?["code"] == nil)
            let request = try #require(reply.request)
            let id = try #require(UUID(uuidString: request))
            #expect(fixture.gate.status(attempt: id) == .delivered)
            #expect(try await screenImage(server, ["request": request]).isUnavailable)
            fixture.gate.disconnect(connection)
        }
        #expect(fixture.user.requests.value.isEmpty)
        #expect(fixture.user.submissions.value.isEmpty)
    }

    @Test func disablingPermissionDuringDecodeOrChangingTheGrantWithholdsAllImages() async throws {
        let fixture = try await VisualFixture.make()
        defer { fixture.remove() }
        let trust = fixture.trust
        let locked = fixture.locked
        let gate = fixture.gate
        let registration = fixture.registration
        let changes: [@Sendable () -> Void] = [
            { trust.access.update { $0 = nil } },
            { trust.access.update { $0 = .review } },
            { trust.access.update { $0 = .full(UUID()) } },
            { trust.owners.update { $0[registration] = "codex" } },
            { locked.update { $0 = true } },
            { gate.permissionChanged(registration: registration) },
            { gate.revokeAll() },
        ]
        for change in changes {
            locked.update { $0 = false }
            trust.access.update { $0 = .full(UUID()) }
            trust.owners.update { $0[registration] = "t3" }
            let connection = try fixture.connect()
            let opened = fixture.opens.value
            let server = try fixture.server(on: connection, whileDecoding: change)
            let reply = try await screenImage(server, ["at": fixture.at(2)])
            #expect(fixture.opens.value > opened)
            #expect(reply.isUnavailable)
            #expect(reply.images.isEmpty)
            #expect(!reply.isAwaiting)
            fixture.gate.disconnect(connection)
        }
        #expect(fixture.user.requests.value.isEmpty)
    }

    @Test func noImageCanReturnWhenAccessIsRevokedAndRestoredDuringTheSameRead() async throws {
        let fixture = try await VisualFixture.make()
        defer { fixture.remove() }
        let trust = fixture.trust
        trust.access.update { $0 = .full(UUID()) }
        let decoded = VisualLocks(false)
        let server = try fixture.server(whileDecoding: {
            decoded.update { $0 = true }
            trust.access.update { $0 = .review }
            trust.access.update { $0 = .full(UUID()) }
        })
        let reply = try await screenImage(server, ["at": fixture.at(2)])
        #expect(decoded.value)
        #expect(reply.isUnavailable)
        #expect(reply.images.isEmpty)
        #expect(fixture.user.requests.value.isEmpty)
    }

    @Test func aLockedOrRevokedClientCannotOpenTheMovieOrShowAReview() async throws {
        let fixture = try await VisualFixture.make()
        defer { fixture.remove() }
        fixture.trust.access.update { $0 = .full(UUID()) }
        let server = try fixture.server()
        fixture.locked.update { $0 = true }
        #expect(try await screenImage(server, ["at": fixture.at(2)]).isUnavailable)
        #expect(throws: VisualAttestRefusal.self) { try fixture.connect() }
        fixture.locked.update { $0 = false }
        fixture.trust.owners.update { $0.removeAll() }
        #expect(try await screenImage(server, ["at": fixture.at(2)]).isUnavailable)
        #expect(fixture.opens.value == 0)
        #expect(fixture.user.requests.value.isEmpty)
    }

    @Test func directAccessKeepsExclusionsAndDoesNotOpenAnEmptyReview() async throws {
        let fixture = try await VisualFixture.make()
        defer { fixture.remove() }
        let server = try fixture.server()
        for access in [VisualPermission.review, .full(UUID())] {
            fixture.trust.access.update { $0 = access }
            for config in [
                #"{"claudeHiddenBundleIDs":["example.sketch"]}"#,
                #"{"excludedBundleIDs":["example.sketch"]}"#,
                #"{"visualRecord":{"enabled":false}}"#,
            ] {
                try fixture.configure(config)
                let reply = try await screenImage(server, ["at": fixture.at(2)])
                #expect(reply.isUnavailable)
                #expect(!reply.isAwaiting)
            }
        }
        #expect(fixture.opens.value == 0)
        #expect(fixture.user.requests.value.isEmpty)
        try fixture.configure("{}")
        #expect(try await screenImage(server, ["at": fixture.at(2)]).images.count == 1)
    }

    @Test func fullAccessDeliversTheBoundedSequenceAndOnlyTheRequestedCrop() async throws {
        var limits = VisualFixture.limits
        limits.regions = true
        let fixture = try await VisualFixture.make(limits: limits)
        defer { fixture.remove() }
        fixture.trust.access.update { $0 = .full(UUID()) }
        let server = try fixture.server()
        let sequence = try await screenImage(
            server,
            ["since": fixture.at(0), "until": fixture.at(8)]
        )
        #expect(sequence.images.count == 3)
        let region = try #require(VisualRegion("100,100,400,400"))
        let id = try #require(fixture.frames[1].id)
        let expected = try await fixture.queries().visualPreview(
            frameID: id,
            region: region,
            origin: fixture.origin
        ).get()
        let part = try await screenImage(
            server,
            ["at": fixture.at(2), "display": 1, "region": "100,100,400,400"]
        )
        #expect(part.images == [expected.image])
        #expect(part.stills.first?["region"] != nil)
        #expect(fixture.user.requests.value.isEmpty)
        #expect(fixture.user.submissions.value.isEmpty)
    }
}
