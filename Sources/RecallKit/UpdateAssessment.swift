import CryptoKit
import Foundation

struct UpdateAssessment {
    struct Review: Codable {
        let channel: String
        let installed: UpdateBuild
        let candidate: UpdateBuild
        let installedSequence: UInt64
        let candidateSequence: UInt64
        let issuedAt: Int64
        let expiresAt: Int64

        func signingBytes() throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return Data("recall.release-review.v1\n".utf8) + (try encoder.encode(self))
        }
    }

    struct SignedReview: Codable {
        let payload: Review
        let signature: Data
    }

    struct History {
        let installedSequence: UInt64
        let highWater: UInt64
        let lastObserved: Date
    }

    enum Decision: Equatable {
        case uncertain, baseline, notDue, current, unreviewed, expired, replay, incompatible
        case paused, call, unsafeCapture
        case eligible(sequence: UInt64)
    }

    struct Report {
        let installed: UpdateBuild
        let candidate: UpdateBuild
        let decision: Decision
        let nextCheck: Date?
    }

    let channel: String
    let publicKey: Curve25519.Signing.PublicKey
    let identity: UpdateIdentity

    init(
        channel: String,
        publicKey: Curve25519.Signing.PublicKey,
        identity: UpdateIdentity = UpdateIdentity()
    ) {
        self.channel = channel
        self.publicKey = publicKey
        self.identity = identity
    }

    func authenticates(_ review: SignedReview) throws -> Bool {
        guard review.signature.count == 64,
            !channel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            channel.utf8.elementsEqual(review.payload.channel.utf8)
        else { return false }
        return publicKey.isValidSignature(review.signature, for: try review.payload.signingBytes())
    }

    func assess(
        installed: URL,
        candidate: URL,
        review: SignedReview?,
        history: History,
        trigger: UpdateCheck.Trigger,
        benchmark: UpdateCheck.Benchmark,
        now: Date,
        schema: Int?,
        paused: Bool,
        safety: UpdateTransaction.Safety
    ) throws -> Report {
        let old = try identity.inspect(bundle: installed)
        let new = try identity.inspect(bundle: candidate)
        func report(_ decision: Decision, next: Date? = nil) -> Report {
            Report(installed: old, candidate: new, decision: decision, nextCheck: next)
        }

        let day: TimeInterval = 86_400
        let tomorrow = now.addingTimeInterval(day)
        func observed(_ date: Date) -> Bool {
            date.timeIntervalSince1970.isFinite && date <= now
        }
        guard let seconds = Int64(exactly: now.timeIntervalSince1970.rounded(.down)),
            tomorrow > now,
            tomorrow.timeIntervalSince1970.isFinite, observed(history.lastObserved),
            history.highWater >= history.installedSequence
        else { return report(.uncertain) }

        var due = now
        var next: Date?
        if case .active(let start) = benchmark {
            guard observed(start) else { return report(.uncertain) }
            due = max(due, start.addingTimeInterval(day))
        }
        if case .daily(let last) = trigger {
            if let last {
                guard observed(last) else { return report(.uncertain) }
                due = max(due, last.addingTimeInterval(day))
            }
            next = tomorrow
        }

        func authenticatedReview() throws -> Review? {
            guard let review, review.payload.installed == old, review.payload.candidate == new,
                try authenticates(review)
            else { return nil }
            return review.payload
        }

        let signed = try authenticatedReview()
        let approval = signed.map {
            UpdateCheck.Approval(installed: $0.installed, candidate: $0.candidate)
        }
        let check = UpdateCheck(
            installed: old,
            candidate: new,
            approval: approval,
            benchmark: benchmark
        )
        switch check.decision(at: now, trigger: trigger) {
        case .baseline: return report(.baseline, next: due)
        case .notDue: return report(.notDue, next: due)
        case .uncertain: return report(.uncertain)
        case .current: return report(.current, next: next)
        case .unreviewed: return report(.unreviewed, next: next)
        case .incompatible: return report(.incompatible, next: next)
        case .eligible: break
        }

        guard let signed, let approval, signed.installedSequence == history.installedSequence,
            signed.issuedAt < signed.expiresAt, signed.issuedAt <= seconds
        else { return report(.uncertain) }
        guard seconds < signed.expiresAt else {
            return report(.expired, next: next)
        }
        guard signed.candidateSequence > history.highWater else {
            return report(.replay, next: next)
        }
        guard schema == old.schema else { return report(.incompatible, next: next) }
        do {
            try identity.verifyUpgrade(
                installed: installed,
                candidate: candidate,
                approval: approval,
                review: (signed, publicKey.rawRepresentation)
            )
        } catch UpdateIdentity.Failure.identityMismatch {
            return report(.incompatible, next: next)
        }

        if paused { return report(.paused, next: next) }
        switch safety {
        case .call: return report(.call, next: next)
        case .unsafeCapture: return report(.unsafeCapture, next: next)
        case .uncertain: return report(.uncertain)
        case .safe: return report(.eligible(sequence: signed.candidateSequence), next: next)
        }
    }
}
