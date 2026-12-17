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
        case open, waiting, approved
        case refused(ShareRefusal)
    }

    private var shown: (material: ShareMaterial, phase: Phase)? {
        switch model.state {
        case .empty, .cancelled: nil
        case .reviewing(let material): (material, .open)
        case .submitting(let material): (material, .waiting)
        case .approved(let material): (material, .approved)
        case .refused(let material, let reason): (material, .refused(reason))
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
        let checking = phase == .open && model.replaced && material.screenCount > 0
        return (checking ? [check] : []) + [
            ShareButton(
                title: phase == .approved ? "Revoke" : "Cancel",
                enabled: true,
                cancels: true,
                action: model.cancel
            ),
            ShareButton(
                title: "Approve once",
                enabled: phase == .open && !model.replaced && material.screenCount > 0,
                cancels: false,
                action: { _ = model.approve(material.fingerprint, presentation: presentation) }
            ),
        ]
    }

    var headline: String {
        guard let shown else {
            return model.state == .empty ? "Nothing selected" : "No active approval"
        }
        let name = shown.material.recipient.app.displayName
        return switch shown.phase {
        case .open, .waiting: "Share with \(name)?"
        case .approved: "Approved once for \(name)"
        case .refused: "Not approved for \(name)"
        }
    }

    var detail: String? {
        shown.map { "Connection \($0.material.recipient.registration.uuidString.prefix(8))" }
    }

    var warning: String? {
        guard let shown, shown.material.screenCount > 0 else { return nil }
        return "Images can show private text. Recall can’t hide it."
    }

    var status: String? {
        guard let shown else { return nil }
        return switch shown.phase {
        case .open where model.replaced && shown.material.screenCount > 0:
            "The preview or recipient changed. Check both before approving."
        case .open, .approved: shown.material.summary
        case .waiting: "Waiting for confirmation…"
        case .refused(let reason): reason.message
        }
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
                HStack(spacing: 6) {
                    Text(detail ?? "")
                        .accessibilityIdentifier("recall.share.recipient")
                    Text("·").accessibilityHidden(true)
                    Text(
                        material.time,
                        format: .dateTime.year().month(.abbreviated).day().hour()
                            .minute(.twoDigits).second(.twoDigits).timeZone()
                    )
                    .accessibilityIdentifier("recall.share.time")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(material.frames, id: \.capturedAt) { frame in
                        tile(frame, height: material.frames.count == 1 ? 232 : 150)
                    }
                }
                if let warning {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .accessibilityIdentifier("recall.share.warning")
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

    private func tile(_ frame: ShareFrame, height: CGFloat) -> some View {
        let time = frame.capturedAt.formatted(.dateTime.hour().minute().second())
        let label =
            switch frame {
            case .screen: "Screen at \(time)"
            case .withheld(_, let reason): "\(reason.message) at \(time)"
            }
        return VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(.black.opacity(0.08))
                switch frame {
                case .screen(let still):
                    if let image = NSImage(data: still.jpeg) {
                        Image(nsImage: image).resizable().scaledToFit()
                    }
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
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.06)))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            Text(time)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }
}
