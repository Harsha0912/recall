import Foundation
import Observation
import RecallKit
import RecallServer

@MainActor
final class VisualShareCoordinator {
    let model: ShareApprovalModel
    let deliveries: VisualDeliveries
    private let gate: any VisualGating
    private let link: VisualShareLink
    private let preview: VisualPreviewing
    private let present: @MainActor (ShareApprovalModel) -> Void
    private let dismiss: @MainActor () -> Void
    private let pairingCode: @Sendable (UUID) -> String?
    private var events: Task<Void, Never>?
    private var reviewing: UUID?
    private var generation = 0
    private(set) var locked = false

    init(
        gate: any VisualGating,
        preview: @escaping VisualPreviewing,
        present: @escaping @MainActor (ShareApprovalModel) -> Void,
        dismiss: @escaping @MainActor () -> Void,
        pairingCode: @escaping @Sendable (UUID) -> String?,
        deliveries: VisualDeliveries = VisualDeliveries(),
        model: (any ShareApprovalSink) -> ShareApprovalModel = { ShareApprovalModel(sink: $0) }
    ) {
        self.gate = gate
        self.preview = preview
        self.present = present
        self.dismiss = dismiss
        self.pairingCode = pairingCode
        self.deliveries = deliveries
        link = VisualShareLink(gate: gate, preview: preview, deliveries: deliveries)
        self.model = model(link)
    }

    func start(_ stream: AsyncStream<VisualEvent>) {
        guard events == nil else { return }
        events = Task { [weak self] in
            for await event in stream {
                guard let self else { return }
                await self.handle(event)
            }
        }
        watchCancel()
    }

    func stop() {
        events?.cancel()
        events = nil
        close()
    }

    func sessionChanged(locked: Bool) {
        self.locked = locked
        if locked { close() }
    }

    func handle(_ event: VisualEvent) async {
        switch event {
        case .requested(let pending):
            await review(pending)
        case .changed(let attempt, let status, let time):
            link.gateChanged(attempt: attempt, to: status, at: time)
            guard attempt == reviewing, case .reviewing(let material) = model.state,
                let ending = ShareEnding(ended: status, at: time)
            else { return }
            reviewing = nil
            link.withdrawOffers(for: attempt)
            if status == .revoked || status == .declined {
                model.cancel()
                dismiss()
            } else {
                model.requestEnded(ending, for: material.fingerprint)
            }
        }
    }

    private func review(_ pending: VisualPending) async {
        let started = generation
        var open: Bool { !locked && generation == started }
        guard open,
            let recipient = Self.recipient(
                pending,
                pairing: pairingCode(pending.recipient.session)
            ),
            (1...ShareMaterial.frameLimit).contains(pending.candidates.count)
        else { return }
        var stills: [ShareStill] = []
        for candidate in pending.candidates {
            guard open, let shown = await still(candidate, display: pending.display) else {
                return
            }
            stills.append(shown)
        }
        let shown = Self.showable(stills, around: pending.ask.time)
        guard open, shown.count == pending.candidates.count,
            let material = ShareMaterial(
                time: pending.ask.time,
                recipient: recipient,
                frames: shown.map { .screen($0) }
            )
        else { return }
        if let earlier = reviewing { link.withdrawOffers(for: earlier) }
        link.offer(material, attempt: pending.attempt, recipient: pending.recipient)
        reviewing = pending.attempt
        model.review(material)
        present(model)
    }

    static func recipient(_ pending: VisualPending, pairing: String?) -> ShareRecipient? {
        guard let kind = VisualClientKind(rawValue: pending.recipient.client.kind) else {
            return nil
        }
        let launcher = pending.recipient.client.launcher
        return ShareRecipient(
            name: "\(kind.displayName) session",
            registration: pending.recipient.registration,
            launcher: "\(launcher.identifier) (\(launcher.team))",
            pairing: pairing,
            code: pending.code
        )
    }

    static func showable(_ stills: [ShareStill], around time: Date) -> [ShareStill] {
        let ordered = stills.sorted { $0.capturedAt < $1.capturedAt }
        guard
            let first = ordered.first(where: {
                abs($0.capturedAt.timeIntervalSince(time)) <= ShareMaterial.span
            })
        else { return [] }
        return ordered.filter {
            $0.displayID == first.displayID && $0.capturedAt >= first.capturedAt
                && $0.capturedAt.timeIntervalSince(first.capturedAt) <= ShareMaterial.span
                && abs($0.capturedAt.timeIntervalSince(time)) <= ShareMaterial.span
        }
    }

    private func still(_ frameID: Int64, display: UInt32?) async -> ShareStill? {
        guard case .success(let still) = await preview(frameID), still.frameID == frameID,
            display.map({ $0 == still.displayID }) ?? true
        else { return nil }
        return ShareStill(
            frameID: still.frameID,
            displayID: still.displayID,
            capturedAt: still.capturedAt,
            jpeg: still.image
        )
    }

    private func close() {
        generation += 1
        if let attempt = reviewing {
            link.withdrawOffers(for: attempt)
            if !link.submitted(attempt) { gate.decline(attempt: attempt) }
        }
        reviewing = nil
        link.abandonRecording()
        gate.revokeAll()
        model.cancel()
        dismiss()
    }

    private func watchCancel() {
        withObservationTracking {
            _ = model.state
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.events != nil else { return }
                if case .cancelled = self.model.state, let attempt = self.reviewing,
                    !self.link.submitted(attempt)
                {
                    self.reviewing = nil
                    self.link.withdrawOffers(for: attempt)
                    self.gate.decline(attempt: attempt)
                }
                self.watchCancel()
            }
        }
    }
}

extension VisualAsk {
    var time: Date {
        switch self {
        case .instant(let at): at
        case .interval(let since, _): since
        }
    }
}
