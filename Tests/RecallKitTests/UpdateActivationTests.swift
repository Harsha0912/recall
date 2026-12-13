import CryptoKit
import Foundation
import RecallTestSupport
import Testing

@testable import RecallKit

struct UpdateActivationTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let installed = String(repeating: "a", count: 40)
    private let target = String(repeating: "b", count: 40)
    private let key = SymmetricKey(size: .bits256)
    private let files = FileManager.default

    private func fixture(_ body: (URL, UpdateActivation, UpdateActivation) throws -> Void) throws {
        let root = try UpdateProbeFixture.root(id: UUID())
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        try body(
            root,
            UpdateActivation(directory: root, key: key, installed: installed),
            UpdateActivation(directory: root, key: key, installed: installed)
        )
    }

    private func publish(_ host: UpdateActivation) throws -> UpdateActivation.Offer {
        try host.offer(
            candidate: target,
            nextDaily: now.addingTimeInterval(60),
            at: now,
            expires: now.addingTimeInterval(300)
        )
    }

    @Test func manualRequestIsImmutableAndConsumedOnce() throws {
        try fixture { root, host, app in
            #expect(try app.current(at: now) == nil)
            let offer = try publish(host)
            #expect(try app.current(at: now) == offer)
            #expect(try host.take(expected: offer.id, at: now) == nil)
            let requested = try app.request(.manual, expected: offer.id, at: now)
            #expect(requested.requested && requested.id == offer.id)
            #expect(try app.current(at: now) == requested)
            #expect(throws: (any Error).self) { try publish(host) }
            for trigger in [UpdateActivation.Trigger.manual, .daily] {
                #expect(throws: (any Error).self) {
                    try app.request(trigger, expected: offer.id, at: offer.nextDaily)
                }
            }
            let file = root.appendingPathComponent("update-session/activation.sealed")
            let sealed = try Data(contentsOf: file)
            #expect(try host.take(expected: offer.id, at: offer.nextDaily) == .manual)
            #expect(try host.take(expected: offer.id, at: offer.nextDaily) == nil)
            #expect(try app.current(at: offer.nextDaily) == nil)
            try sealed.write(to: file)
            #expect(throws: (any Error).self) {
                try host.take(expected: offer.id, at: offer.nextDaily)
            }
        }
    }

    @Test func restoredPendingOfferCannotResetTheRequest() throws {
        try fixture { root, host, app in
            let offer = try publish(host)
            let file = root.appendingPathComponent("update-session/activation.sealed")
            let pending = try Data(contentsOf: file)
            _ = try app.request(.manual, expected: offer.id, at: now)
            try pending.write(to: file)
            #expect(throws: (any Error).self) {
                try app.request(.daily, expected: offer.id, at: offer.nextDaily)
            }
        }
    }

    @Test func dailyRequiresDueTimeAndLatestOffer() throws {
        try fixture { _, host, app in
            let old = try publish(host)
            let offer = try publish(host)
            #expect(old.id != offer.id)
            #expect(throws: (any Error).self) {
                try app.request(.manual, expected: old.id, at: now)
            }
            #expect(throws: (any Error).self) {
                try app.request(.daily, expected: offer.id, at: now)
            }
            _ = try app.request(.daily, expected: offer.id, at: offer.nextDaily)
            #expect(throws: (any Error).self) {
                try host.take(expected: old.id, at: offer.nextDaily)
            }
            #expect(throws: (any Error).self) { try host.take(expected: offer.id, at: now) }
            #expect(try host.take(expected: offer.id, at: offer.nextDaily) == .daily)
        }
    }

    @Test func expiryAndClockReversalFailClosed() throws {
        try fixture { _, host, app in
            let offer = try publish(host)
            let end = now.addingTimeInterval(300)
            #expect(try app.current(at: offer.nextDaily) == offer)
            #expect(throws: (any Error).self) {
                try app.request(.manual, expected: offer.id, at: now)
            }
            #expect(throws: (any Error).self) {
                try app.request(.daily, expected: offer.id, at: end)
            }
            #expect(try app.current(at: end) == nil)
            #expect(throws: (any Error).self) { try app.current(at: offer.nextDaily) }
        }
        try fixture { _, host, app in
            let offer = try publish(host)
            _ = try app.request(.manual, expected: offer.id, at: now)
            #expect(try host.take(expected: offer.id, at: now.addingTimeInterval(300)) == nil)
        }
    }

    @Test func pollingPreservesCiphertextAndRejectsClockReversal() throws {
        try fixture { root, host, app in
            let offer = try publish(host)
            let file = root.appendingPathComponent("update-session/activation.sealed")
            let original = try Data(contentsOf: file)
            for offset in [1.0, 2.0, 3.0] {
                let time = now.addingTimeInterval(offset)
                #expect(try app.current(at: time) == offer)
                #expect(try host.take(expected: offer.id, at: time) == nil)
            }
            #expect(try Data(contentsOf: file) == original)
            #expect(throws: (any Error).self) { try app.current(at: now) }
            #expect(throws: (any Error).self) { try host.take(expected: offer.id, at: now) }
        }
    }

    @Test func ownerExpirySurvivesReopeningAndClockRollback() throws {
        try fixture { root, host, app in
            let offer = try publish(host)
            _ = try app.request(.manual, expected: offer.id, at: now)
            let end = now.addingTimeInterval(300)
            #expect(try host.take(expected: offer.id, at: end) == nil)
            let fresh = UpdateActivation(directory: root, key: key, installed: installed)
            #expect(throws: (any Error).self) { try fresh.current(at: now) }
            #expect(throws: (any Error).self) { try fresh.take(expected: offer.id, at: now) }
            #expect(try fresh.current(at: end) == nil)
            #expect(try fresh.take(expected: offer.id, at: end) == nil)
        }
    }

    @Test func authenticationBindsLaunchAndInstalledRevision() throws {
        try fixture { root, host, _ in
            _ = try publish(host)
            for other in [
                UpdateActivation(
                    directory: root,
                    key: SymmetricKey(size: .bits256),
                    installed: installed
                ),
                UpdateActivation(
                    directory: root,
                    key: key,
                    installed: String(repeating: "c", count: 40)
                ),
            ] {
                #expect(throws: (any Error).self) { try other.current(at: now) }
            }
            let file = root.appendingPathComponent("update-session/activation.sealed")
            var bytes = try Data(contentsOf: file)
            bytes[0] ^= 1
            try bytes.write(to: file)
            #expect(throws: (any Error).self) { try host.current(at: now) }
        }
    }

    @Test func invalidOffersNeverPublish() throws {
        try fixture { root, host, app in
            let invalid = Date(timeIntervalSince1970: .infinity)
            for candidate in [target.uppercased(), installed, "12345678", target + "\n"] {
                #expect(throws: (any Error).self) {
                    try host.offer(
                        candidate: candidate,
                        nextDaily: now,
                        at: now,
                        expires: now.addingTimeInterval(1)
                    )
                }
            }
            for expires in [now, now.addingTimeInterval(301), invalid] {
                #expect(throws: (any Error).self) {
                    try host.offer(candidate: target, nextDaily: now, at: now, expires: expires)
                }
            }
            #expect(throws: (any Error).self) {
                try host.offer(
                    candidate: target,
                    nextDaily: invalid,
                    at: now,
                    expires: now.addingTimeInterval(1)
                )
            }
            #expect(throws: (any Error).self) {
                try publish(UpdateActivation(directory: root, key: key, installed: "abc"))
            }
            #expect(throws: (any Error).self) {
                try publish(
                    UpdateActivation(
                        directory: root,
                        key: SymmetricKey(size: .bits128),
                        installed: installed
                    )
                )
            }
            let visible = try app.current(at: now)
            #expect(visible == nil)
        }
    }

    @Test func refusesLinkedDirectoriesAndRecords() throws {
        try fixture { root, host, app in
            let session = root.appendingPathComponent("update-session")
            let redirected = root.appendingPathComponent("redirected")
            try files.createDirectory(
                at: redirected,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
            try files.createSymbolicLink(at: session, withDestinationURL: redirected)
            #expect(throws: (any Error).self) { try publish(host) }
            #expect(try files.contentsOfDirectory(atPath: redirected.path).isEmpty)
            try files.removeItem(at: session)
            _ = try publish(host)
            let file = session.appendingPathComponent("activation.sealed")
            let saved = redirected.appendingPathComponent("saved")
            try files.moveItem(at: file, to: saved)
            try files.createSymbolicLink(at: file, withDestinationURL: saved)
            #expect(throws: (any Error).self) { try app.current(at: now) }
        }
    }
}
