import CryptoKit
import Foundation
import Testing

@testable import RecallKit

private typealias Gate = UpdateAssessment
private let epoch: Int64 = 1_800_000_000
private let now = Date(timeIntervalSince1970: Double(epoch))
private let day: TimeInterval = 86_400

private struct Pair {
    let old: URL
    let new: URL
    let key = Curve25519.Signing.PrivateKey()
    let identity = UpdateIdentity(check: signed)

    func review(
        source: UInt64 = 4,
        target: UInt64 = 6,
        issued: Int64 = epoch - 10,
        expires: Int64 = epoch + 60,
        channel: String = "stable"
    ) throws -> Gate.SignedReview {
        let payload = Gate.Review(
            channel: channel,
            installed: try identity.inspect(bundle: old),
            candidate: try identity.inspect(bundle: new),
            installedSequence: source,
            candidateSequence: target,
            issuedAt: issued,
            expiresAt: expires
        )
        return try Gate.SignedReview(
            payload: payload,
            signature: key.signature(for: payload.signingBytes())
        )
    }

    func assess(
        _ review: Gate.SignedReview?,
        trigger: UpdateCheck.Trigger = .manual,
        benchmark: UpdateCheck.Benchmark = .inactive,
        highWater: UInt64 = 5,
        observed: Date = now,
        time: Date = now,
        schema: Int? = 7,
        paused: Bool = false,
        safety: UpdateTransaction.Safety = .safe
    ) throws -> Gate.Report {
        let gate = Gate(channel: "stable", publicKey: key.publicKey, identity: identity)
        return try gate.assess(
            installed: old,
            candidate: new,
            review: review,
            history: .init(installedSequence: 4, highWater: highWater, lastObserved: observed),
            trigger: trigger,
            benchmark: benchmark,
            now: time,
            schema: schema,
            paused: paused,
            safety: safety
        )
    }
}

private func withPair(_ body: (Pair, StagedApp, StagedApp) throws -> Void) throws {
    try staged { old in
        try staged { app in
            var new = app
            new.info["RecallRevision"] = String(repeating: "b", count: 40)
            try new.save()
            try body(Pair(old: old.root, new: new.root), old, new)
        }
    }
}

@Suite
struct UpdateAssessmentTests {
    @Test func sameVersionUsesSignedOrderForBothTriggers() throws {
        try withPair { pair, _, _ in
            let signed = try pair.review()
            let encoded = try JSONEncoder().encode(signed)
            let decoded = try JSONDecoder().decode(Gate.SignedReview.self, from: encoded)
            let yesterday = now.addingTimeInterval(-day)
            let recent = now.addingTimeInterval(1 - day)
            for trigger in [UpdateCheck.Trigger.manual, .daily(lastCheck: yesterday)] {
                let result = try pair.assess(
                    decoded,
                    trigger: trigger,
                    benchmark: .active(since: yesterday)
                )
                #expect(result.decision == .eligible(sequence: 6))
                #expect(result.installed.version == result.candidate.version)
                #expect(result.installed.revision != result.candidate.revision)
                let early = try pair.assess(
                    decoded,
                    trigger: trigger,
                    benchmark: .active(since: recent)
                )
                #expect(early.decision == .baseline)
                #expect(early.nextCheck == now.addingTimeInterval(1))
            }
            let delayed = try pair.assess(signed, trigger: .daily(lastCheck: recent))
            #expect(delayed.decision == .notDue)
            #expect(delayed.nextCheck == now.addingTimeInterval(1))
            #expect(try pair.assess(signed).nextCheck == nil)
            #expect(
                try pair.assess(signed, trigger: .daily(lastCheck: nil)).nextCheck
                    == now.addingTimeInterval(day)
            )
            let current = Pair(old: pair.old, new: pair.old)
            #expect(try current.assess(nil).decision == .current)
        }
    }

    @Test func requiresTrustedExactReview() throws {
        try withPair { pair, old, new in
            let signed = try pair.review()
            let foreign = Pair(old: pair.old, new: pair.new)
            let altered = Gate.SignedReview(
                payload: try pair.review(target: 8).payload,
                signature: signed.signature
            )
            #expect(try pair.assess(nil).decision == .unreviewed)
            #expect(try foreign.assess(signed).decision == .unreviewed)
            #expect(try pair.assess(altered).decision == .unreviewed)
            #expect(try pair.assess(pair.review(channel: "preview")).decision == .unreviewed)
            try new.write(Data([1]), "Resources/change")
            #expect(try pair.assess(signed).decision == .unreviewed)
            let refreshed = try pair.review()
            try old.write(Data([2]), "Resources/change")
            #expect(try pair.assess(refreshed).decision == .unreviewed)
        }
    }

    @Test func rejectsReplayAndClockAnomalies() throws {
        try withPair { pair, _, _ in
            let signed = try pair.review()
            let future = now.addingTimeInterval(1)
            #expect(try pair.assess(signed, highWater: 6).decision == .replay)
            #expect(try pair.assess(signed, highWater: 7).decision == .replay)
            #expect(try pair.assess(pair.review(target: 4)).decision == .replay)
            #expect(try pair.assess(pair.review(source: 3)).decision == .uncertain)
            #expect(try pair.assess(signed, highWater: 3).decision == .uncertain)
            #expect(try pair.assess(pair.review(expires: epoch)).decision == .expired)
            #expect(try pair.assess(pair.review(issued: epoch + 1)).decision == .uncertain)
            #expect(
                try pair.assess(signed, time: .init(timeIntervalSince1970: .nan)).decision
                    == .uncertain
            )
            #expect(try pair.assess(signed, observed: future).decision == .uncertain)
            #expect(
                try pair.assess(signed, trigger: .daily(lastCheck: future)).decision == .uncertain
            )
            #expect(
                try pair.assess(signed, benchmark: .active(since: future)).decision == .uncertain
            )
            #expect(try pair.assess(signed, benchmark: .unknown).decision == .uncertain)
        }
    }

    @Test func signedReviewCannotOverrideLiveSafetyOrCompatibility() throws {
        try withPair { pair, old, app in
            let signed = try pair.review()
            #expect(try pair.assess(signed, paused: true).decision == .paused)
            #expect(try pair.assess(signed, safety: .call).decision == .call)
            #expect(try pair.assess(signed, safety: .unsafeCapture).decision == .unsafeCapture)
            #expect(try pair.assess(signed, safety: .uncertain).decision == .uncertain)
            #expect(try pair.assess(signed, schema: nil).decision == .incompatible)
            #expect(try pair.assess(signed, schema: 8).decision == .incompatible)
            var new = app
            new.info["RecallSchemaVersion"] = 8
            try new.save()
            #expect(try pair.assess(pair.review()).decision == .incompatible)
            try app.save()
            try old.binary("MacOS/recall-digest-worker")
            try old.framework("llama")
            #expect(try pair.assess(pair.review()).decision == .incompatible)
        }
    }
}
