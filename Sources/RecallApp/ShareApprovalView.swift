import AppKit
import SwiftUI

struct ShareButton {
    let title: String
    let enabled: Bool
    let cancels: Bool
    var leading = false
    let action: @MainActor () -> Void
}

@MainActor
struct ShareApprovalView: View {
    let model: ShareApprovalModel

    private enum Phase: Equatable {
        case open, waiting
        case approved(until: Date)
        case refused(ShareRefusal)
        case ended(ShareEnding)
    }

    private var shown: (material: ShareMaterial, phase: Phase)? {
        switch model.state {
        case .empty, .cancelled: nil
        case .reviewing(let material): (material, .open)
        case .submitting(let material): (material, .waiting)
        case .approved(let material, let until): (material, .approved(until: until))
        case .refused(let material, let reason): (material, .refused(reason))
        case .ended(let material, let ending): (material, .ended(ending))
        }
    }

    var buttons: [ShareButton] {
        guard let shown else { return [] }
        let material = shown.material
        let phase = shown.phase
        let presentation = model.presentation
        let check = ShareButton(
            title: "Use this preview",
            enabled: true,
            cancels: false,
            leading: true,
            action: { model.useReplacement(presentation) }
        )
        if case .ended = phase {
            return [ShareButton(title: "Done", enabled: true, cancels: true, action: model.cancel)]
        }
        let approved = if case .approved = phase { true } else { false }
        let checking = phase == .open && model.replaced && material.screenCount > 0
        return (checking ? [check] : []) + [
            ShareButton(
                title: approved ? "Revoke" : "Cancel",
                enabled: true,
                cancels: true,
                action: model.cancel
            ),
            ShareButton(
                title: "Approve once",
                enabled: phase == .open && !model.replaced && material.screenCount > 0
                    && material.recipient.isReadable,
                cancels: false,
                action: { _ = model.approve(material.fingerprint, presentation: presentation) }
            ),
        ]
    }

    var headline: String {
        guard let shown else {
            return model.state == .empty ? "Nothing selected" : "No active approval"
        }
        let name = Self.name(shown.material.recipient)
        return switch shown.phase {
        case .open, .waiting: "Share with \(name)?"
        case .approved: "Approved once for \(name)"
        case .refused: "Not approved for \(name)"
        case .ended(.released): "Released to \(name)"
        case .ended(.uncertain): "Possibly released to \(name)"
        case .ended: "Not released to \(name)"
        }
    }

    var detail: String? {
        guard let material = shown?.material else { return nil }
        let recipient = material.recipient
        let parts: [String?] = [
            recipient.launcher.map { _ in
                recipient.readableLauncher.map { "Started by \($0)" }
                    ?? "Started by an app Recall can’t name"
            },
            recipient.readablePairing.map { "Paired \($0)" }
                ?? (recipient.pairing == nil ? "Not paired" : "Pairing code unreadable"),
            recipient.readableCode.map { "Request \($0)" }
                ?? (recipient.code == nil ? "No request code" : "Request code unreadable"),
            "Connection \(recipient.registration.uuidString.prefix(8))",
            material.displayID.map { "Display \($0)" },
        ]
        return parts.compactMap(\.self).joined(separator: "\n")
    }

    var consequence: String? {
        guard let shown, shown.material.screenCount > 0 else { return nil }
        let name = Self.name(shown.material.recipient)
        let limit =
            "Revoke stops a release that hasn’t happened. It can’t take back screens already released."
        let seconds = ShareApprovalModel.lifetime.components.seconds
        return switch shown.phase {
        case .open, .waiting:
            "\(name) can fetch exactly these pixels once, within \(seconds) seconds of approval. "
                + limit
        case .approved(let until):
            "Waiting for \(name) to fetch these pixels once, until "
                + "\(until.formatted(.dateTime.hour().minute().second())). \(limit)"
        case .refused, .ended: nil
        }
    }

    private static func name(_ recipient: ShareRecipient) -> String {
        recipient.readableName ?? "an app Recall can’t name"
    }

    var warning: String? {
        guard let shown, shown.material.screenCount > 0 else { return nil }
        return "Images can show private text. Recall can’t hide it."
    }

    var status: String? {
        guard let shown else { return nil }
        let earlier =
            model.earlierRelease.flatMap { ending in
                ending.released.map {
                    let time = $0.formatted(.dateTime.hour().minute().second())
                    return if case .uncertain = ending {
                        "The earlier approval may have been released at \(time). "
                    } else {
                        "The earlier approval was released at \(time). "
                    }
                }
            } ?? ""
        let current =
            switch shown.phase {
            case .open where !shown.material.recipient.isReadable:
                "Recall can’t show who is asking, so this can’t be approved."
            case .open where model.replaced && shown.material.screenCount > 0:
                "The preview or recipient changed. Check both before approving."
            case .open, .approved: shown.material.summary
            case .waiting: "Waiting for confirmation…"
            case .refused(let reason): reason.message
            case .ended(let ending): ending.message
            }
        return earlier + current
    }

    var body: some View {
        Group {
            if let shown {
                review(shown.material, phase: shown.phase)
            } else {
                ContentUnavailableView(
                    headline,
                    systemImage: model.state == .empty ? "rectangle.dashed" : "xmark.circle"
                )
            }
        }
        .tint(.blue)
        .frame(width: 560)
    }

    private func review(_ material: ShareMaterial, phase: Phase) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(headline)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(detail ?? "")
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("recall.share.recipient")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text(
                    material.time,
                    format: .dateTime.year().month(.abbreviated).day().hour()
                        .minute(.twoDigits).second(.twoDigits).timeZone()
                )
                .accessibilityIdentifier("recall.share.time")
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                if let part = material.part {
                    SharePartView(part: part, height: 200)
                } else {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(material.frames, id: \.capturedAt) { frame in
                            tile(frame, height: material.frames.count == 1 ? 232 : 150)
                        }
                    }
                }
                if let warning {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .accessibilityIdentifier("recall.share.warning")
                }
                if let consequence {
                    Text(consequence)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("recall.share.consequence")
                }
            }
            .padding(24)
            Divider()
            HStack(spacing: 12) {
                switch phase {
                case .open, .approved:
                    Text(status ?? "").foregroundStyle(.secondary)
                case .waiting:
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text(status ?? "").foregroundStyle(.secondary)
                case .refused:
                    Label(status ?? "", systemImage: "exclamationmark.circle")
                        .accessibilityIdentifier("recall.share.refusal")
                case .ended(.released), .ended(.uncertain):
                    Label(status ?? "", systemImage: "paperplane")
                        .accessibilityIdentifier("recall.share.ending")
                case .ended:
                    Label(status ?? "", systemImage: "checkmark.shield")
                        .accessibilityIdentifier("recall.share.ending")
                }
                ForEach(buttons.filter(\.leading), id: \.title, content: footerButton)
                Spacer(minLength: 0)
                ForEach(buttons.filter { !$0.leading }, id: \.title, content: footerButton)
            }
            .font(.callout)
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
    }

    private func footerButton(_ button: ShareButton) -> some View {
        Button(button.title, action: button.action)
            .keyboardShortcut(button.cancels ? .cancelAction : nil)
            .disabled(!button.enabled)
            .accessibilityIdentifier(
                button.leading
                    ? "recall.share.use-preview"
                    : button.cancels ? "recall.share.cancel" : "recall.share.approve"
            )
    }

    private func caption(_ frame: ShareFrame, time: String) -> String {
        guard let still = frame.outgoing else { return time }
        let size = still.jpeg.count.formatted(.byteCount(style: .file))
        return "\(time) · \(still.width)×\(still.height) px · \(size)"
    }

    private func tile(_ frame: ShareFrame, height: CGFloat) -> some View {
        let time = frame.capturedAt.formatted(.dateTime.hour().minute().second())
        let label =
            switch frame {
            case .screen(let still): "Screen at \(time), \(still.width) by \(still.height) pixels"
            case .part(let part):
                "Part of a screen at \(time), \(part.outgoing.width) by \(part.outgoing.height) pixels"
            case .withheld(_, let reason): "\(reason.message) at \(time)"
            }
        return VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: SharePartView.corner, style: .circular)
                    .fill(.black.opacity(0.08))
                switch frame {
                case .screen(let still):
                    Image(decorative: still.image, scale: 1).resizable().scaledToFit()
                        .padding(SharePartView.inset)
                case .part(let part):
                    Image(decorative: part.outgoing.image, scale: 1).resizable().scaledToFit()
                        .padding(SharePartView.inset)
                case .withheld(_, let reason):
                    VStack(spacing: 6) {
                        Image(systemName: "eye.slash")
                        Text(reason.message).multilineTextAlignment(.center)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(8)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: SharePartView.corner, style: .circular))
            .overlay(
                RoundedRectangle(cornerRadius: SharePartView.corner, style: .circular)
                    .strokeBorder(.primary.opacity(0.06))
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            Text(caption(frame, time: time))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }
}
