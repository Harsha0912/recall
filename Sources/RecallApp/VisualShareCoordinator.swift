import Foundation
import Observation
import RecallKit
import RecallServer

typealias VisualRegionSheet =
    @MainActor (
        _ part: ShareStill,
        _ crop: VisualCrop,
        _ context: ShareStill,
        _ recipient: ShareRecipient,
        _ time: Date
    ) -> ShareMaterial?

@MainActor
final class VisualShareCoordinator {
    let model: ShareApprovalModel
    let deliveries: VisualDeliveries
    private let gate: any VisualGating
    private let link: VisualShareLink
    private let preview: VisualPreviewing
    private let present: @MainActor (ShareApprovalModel) -> Void
    private let dismiss: @MainActor () -> Void
    private let regionSheet: VisualRegionSheet
    private var events: Task<Void, Never>?
    private var reviewing: UUID?
    private var generation = 0
    private(set) var locked = false

    init(
        gate: any VisualGating,
        preview: @escaping VisualPreviewing,
        present: @escaping @MainActor (ShareApprovalModel) -> Void,
        dismiss: @escaping @MainActor () -> Void,
        regionSheet: @escaping VisualRegionSheet = { _, _, _, _, _ in nil },
        deliveries: VisualDeliveries = VisualDeliveries(),
        model: (any ShareApprovalSink) -> ShareApprovalModel = { ShareApprovalModel(sink: $0) }
    ) {
        self.gate = gate
        self.preview = preview
        self.present = present
        self.dismiss = dismiss
        self.regionSheet = regionSheet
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
        var open: Bool { !locked && generation == started && !Task.isCancelled }
        guard open, pending.permission == .review else { return }
        var shown = false
        defer { if !shown && open { gate.previewUnavailable(pending.attempt) } }
        guard gate.canReview(pending), let recipient = Self.recipient(pending),
            recipient.isReadable, (1...ShareMaterial.frameLimit).contains(pending.candidates.count)
        else { return }
        let material: ShareMaterial
        var crop: VisualCrop?
        if let region = pending.region {
            guard let built = await regionMaterial(pending, region, recipient, open: { open })
            else { return }
            (material, crop) = built
        } else {
            var stills: [ShareStill] = []
            for candidate in pending.candidates {
                guard open, let shown = await still(candidate, display: pending.display) else {
                    return
                }
                stills.append(shown)
            }
            let shown = Self.showable(stills, around: pending.ask.time)
            guard shown.count == pending.candidates.count,
                let built = ShareMaterial(
                    time: pending.ask.time,
                    recipient: recipient,
                    frames: shown.map { .screen($0) }
                )
            else { return }
            material = built
        }
        guard open, gate.canReview(pending) else { return }
        if let earlier = reviewing { link.withdrawOffers(for: earlier) }
        link.offer(
            material,
            attempt: pending.attempt,
            recipient: pending.recipient,
            crop: crop
        )
        reviewing = pending.attempt
        model.review(material)
        shown = true
        present(model)
    }

    static func recipient(_ pending: VisualPending) -> ShareRecipient? {
        if pending.recipient.client.kind == RemotePairing.kind {
            return ShareRecipient(
                name: "Remote MCP session",
                registration: pending.recipient.registration,
                launcher: "Paired remote client",
                session: pending.recipient.session,
                request: pending.attempt,
                remote: true
            )
        }
        guard let kind = VisualClientKind(rawValue: pending.recipient.client.kind) else {
            return nil
        }
        let launcher = pending.recipient.client.launcher
        return ShareRecipient(
            name: "\(kind.displayName) session",
            registration: pending.recipient.registration,
            launcher: "\(launcher.identifier) (\(launcher.team))",
            session: pending.recipient.session,
            request: pending.attempt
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

    private func regionMaterial(
        _ pending: VisualPending,
        _ region: VisualRegion,
        _ recipient: ShareRecipient,
        open: () -> Bool
    ) async -> (ShareMaterial, VisualCrop)? {
        guard case .instant = pending.ask, pending.candidates.count == 1,
            let frameID = pending.candidates.first, let display = pending.display, open(),
            case .success(let part) = await preview(frameID, region), open(),
            let crop = part.crop, crop.region == region, part.frameID == frameID,
            part.displayID == display,
            case .success(let context) = await preview(frameID, nil), open(),
            context.crop == nil, context.frameID == frameID, context.displayID == display,
            part.capturedAt == context.capturedAt,
            let shownPart = Self.share(part), let shownContext = Self.share(context),
            Self.showable([shownPart], around: pending.ask.time) == [shownPart],
            let material = regionSheet(shownPart, crop, shownContext, recipient, pending.ask.time),
            let shown = material.part, material.outgoing == [shownPart],
            shown.context == shownContext, shown.region == Self.region(crop),
            material.recipient == recipient, material.time == pending.ask.time
        else { return nil }
        return (material, crop)
    }

    static func part(
        _ part: ShareStill,
        _ crop: VisualCrop,
        _ context: ShareStill,
        _ recipient: ShareRecipient,
        _ time: Date
    ) -> ShareMaterial? {
        guard let region = region(crop),
            let shown = SharePart(outgoing: part, context: context, region: region)
        else { return nil }
        return ShareMaterial(time: time, recipient: recipient, frames: [.part(shown)])
    }

    static func region(_ crop: VisualCrop) -> ShareRegion? {
        let asked = crop.region
        guard
            let region = ShareRegion(
                left: asked.left,
                top: asked.top,
                width: asked.width,
                height: asked.height,
                frameWidth: crop.frameWidth,
                frameHeight: crop.frameHeight
            )
        else { return nil }
        let cut = region.pixels
        guard cut.left == crop.left, cut.top == crop.top, cut.width == crop.width,
            cut.height == crop.height
        else { return nil }
        return region
    }

    private static func share(_ still: VisualStill) -> ShareStill? {
        ShareStill(
            frameID: still.frameID,
            displayID: still.displayID,
            capturedAt: still.capturedAt,
            jpeg: still.image
        )
    }

    private func still(_ frameID: Int64, display: UInt32?) async -> ShareStill? {
        guard case .success(let still) = await preview(frameID, nil), still.frameID == frameID,
            still.crop == nil, display.map({ $0 == still.displayID }) ?? true
        else { return nil }
        return Self.share(still)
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
