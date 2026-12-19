import CryptoKit
import Foundation
import RecallServer

protocol VisualGating: AnyObject, Sendable {
    func canReview(_ pending: VisualPending) -> Bool
    func previewUnavailable(_ id: UUID)
    func approve(
        attempt: UUID,
        submission: UUID,
        recipient: VisualRecipient,
        stills: [VisualApprovedStill]
    ) -> VisualApproveOutcome
    @discardableResult func decline(attempt: UUID) -> VisualAttemptStatus?
    func revoke(submission: UUID) -> VisualAttemptStatus
    func revoke(session: UUID)
    func revokeAll()
}

extension VisualGate: VisualGating {}

typealias VisualPreviewing =
    @MainActor (Int64, VisualRegion?) async -> Result<VisualStill, VisualWithheld>

extension ShareEnding {
    init(_ status: VisualAttemptStatus, at time: Date, spent: Bool = false) {
        switch status {
        case .delivered: self = .released(time)
        case .interrupted, .unconfirmed, .sending: self = .uncertain(time)
        case .failed: self = spent ? .unreleased : .blocked
        case .expired: self = .expired
        case .cancelled: self = .replaced
        case .disconnected: self = .disconnected
        case .awaiting, .approved, .delivering, .declined, .revoked: self = .withdrawn
        }
    }

    init?(ended status: VisualAttemptStatus, at time: Date, spent: Bool = false) {
        switch status {
        case .awaiting, .approved, .delivering, .sending: return nil
        default: self.init(status, at: time, spent: spent)
        }
    }
}

final class VisualDeliveries: @unchecked Sendable {
    static let kept = 64

    private let condition = NSCondition()
    private var commits: [UUID: Date] = [:]
    private var endings: [UUID: ShareEnding] = [:]
    private var order: [UUID] = []

    func note(_ event: VisualEvent) {
        guard case .changed(let attempt, let status, let time) = event else { return }
        condition.lock()
        defer { condition.unlock() }
        if status == .sending {
            commits[attempt] = time
        } else if commits[attempt] != nil,
            let ending = ShareEnding(ended: status, at: time, spent: true),
            endings[attempt] == nil
        {
            endings[attempt] = ending
        } else {
            return
        }
        remember(attempt)
        condition.broadcast()
    }

    func spent(_ attempt: UUID) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        return commits[attempt] != nil
    }

    func committed(_ attempt: UUID) -> Date? {
        condition.lock()
        defer { condition.unlock() }
        return commits[attempt]
    }

    func ending(of attempt: UUID, waiting limit: TimeInterval) -> ShareEnding? {
        condition.lock()
        defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(limit)
        while endings[attempt] == nil, condition.wait(until: deadline) {}
        return endings[attempt]
    }

    private func remember(_ attempt: UUID) {
        guard !order.contains(attempt) else { return }
        order.append(attempt)
        while order.count > Self.kept {
            let index = order.firstIndex { endings[$0] != nil } ?? 0
            let oldest = order.remove(at: index)
            commits[oldest] = nil
            endings[oldest] = nil
        }
    }
}

@MainActor
final class VisualShareLink: ShareApprovalSink {
    private struct Offer {
        let attempt: UUID
        let recipient: VisualRecipient
        let crop: VisualCrop?
    }

    private enum Phase {
        case recording(UUID)
        case recorded(UUID)
        case ended(ShareEnding)
    }

    private let gate: any VisualGating
    private let preview: VisualPreviewing
    private let deliveries: VisualDeliveries
    private let now: @MainActor () -> Date
    private var offers: [ShareFingerprint: Offer] = [:]
    private var phases: [UUID: Phase] = [:]
    private var waiters: [UUID: [CheckedContinuation<ShareEnding, Never>]] = [:]

    init(
        gate: any VisualGating,
        preview: @escaping VisualPreviewing,
        deliveries: VisualDeliveries,
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.gate = gate
        self.preview = preview
        self.deliveries = deliveries
        self.now = now
    }

    func offer(
        _ material: ShareMaterial,
        attempt: UUID,
        recipient: VisualRecipient,
        crop: VisualCrop?
    ) {
        offers[material.fingerprint] = Offer(attempt: attempt, recipient: recipient, crop: crop)
    }

    func withdrawOffers(for attempt: UUID) {
        offers = offers.filter { $0.value.attempt != attempt }
    }

    func submitted(_ attempt: UUID) -> Bool {
        phases.values.contains { phase in
            switch phase {
            case .recording(let id), .recorded(let id): id == attempt
            case .ended: false
            }
        }
    }

    func record(_ submission: ShareSubmission) async -> ShareHandoff {
        guard phases[submission.id] == nil, let offer = offers[submission.material.fingerprint]
        else {
            if phases[submission.id] == nil { phases[submission.id] = .ended(.withdrawn) }
            return .refused(.unavailable)
        }
        phases[submission.id] = .recording(offer.attempt)
        var stills: [VisualApprovedStill] = []
        for shown in submission.material.outgoing {
            guard case .recording = phases[submission.id] else { return .refused(.unavailable) }
            guard case .success(let again) = await preview(shown.frameID, offer.crop?.region),
                again.frameID == shown.frameID, again.image == shown.jpeg,
                again.displayID == shown.displayID,
                again.capturedAt == shown.capturedAt, again.crop == offer.crop
            else {
                guard case .recording = phases[submission.id] else { return .refused(.unavailable) }
                settle(submission.id, .withdrawn)
                gate.decline(attempt: offer.attempt)
                return .refused(.stale)
            }
            let digest = SHA256.hash(data: shown.jpeg).map { String(format: "%02x", $0) }.joined()
            stills.append(
                VisualApprovedStill(
                    frameID: shown.frameID,
                    displayID: shown.displayID,
                    capturedAt: shown.capturedAt,
                    sha256: digest,
                    crop: again.crop
                )
            )
        }
        guard case .recording = phases[submission.id] else { return .refused(.unavailable) }
        guard !stills.isEmpty else {
            settle(submission.id, .withdrawn)
            return .refused(.failed)
        }
        let outcome = gate.approve(
            attempt: offer.attempt,
            submission: submission.id,
            recipient: offer.recipient,
            stills: stills
        )
        guard case .recorded(let until) = outcome else {
            settle(submission.id, .withdrawn)
            switch outcome {
            case .unavailable: return .refused(.unavailable)
            case .expired: return .refused(.expired)
            default: return .refused(.failed)
            }
        }
        phases[submission.id] = .recorded(offer.attempt)
        return .confirmed(until: until)
    }

    func revoke(_ submission: ShareSubmission) -> ShareEnding {
        switch phases[submission.id] {
        case .ended(let ending):
            return ending
        case .recorded(let attempt):
            let status = gate.revoke(submission: submission.id)
            if status == .sending {
                return .uncertain(deliveries.committed(attempt) ?? now())
            }
            let ending: ShareEnding =
                switch status {
                case .delivered, .interrupted, .unconfirmed, .failed:
                    deliveries.ending(of: attempt, waiting: 0.25)
                        ?? ShareEnding(
                            status,
                            at: now(),
                            spent: status != .failed || deliveries.spent(attempt)
                        )
                default: ShareEnding(status, at: now())
                }
            settle(submission.id, ending)
            return ending
        case .recording, nil:
            _ = gate.revoke(submission: submission.id)
            settle(submission.id, .withdrawn)
            return .withdrawn
        }
    }

    func ending(of submission: ShareSubmission) async -> ShareEnding {
        if case .ended(let ending) = phases[submission.id] { return ending }
        return await withCheckedContinuation { waiters[submission.id, default: []].append($0) }
    }

    func abandonRecording() {
        for (id, phase) in phases {
            if case .recording = phase { settle(id, .withdrawn) }
        }
    }

    func gateChanged(attempt: UUID, to status: VisualAttemptStatus, at time: Date) {
        let spent = deliveries.spent(attempt)
        guard let ending = ShareEnding(ended: status, at: time, spent: spent) else { return }
        settle(attempt: attempt, ending)
    }

    private func settle(attempt: UUID, _ ending: ShareEnding) {
        for (id, phase) in phases {
            if case .recorded(let recorded) = phase, recorded == attempt { settle(id, ending) }
        }
    }

    private func settle(_ id: UUID, _ ending: ShareEnding) {
        if case .ended = phases[id] { return }
        phases[id] = .ended(ending)
        for waiter in waiters.removeValue(forKey: id) ?? [] { waiter.resume(returning: ending) }
    }
}
