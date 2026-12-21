import AppKit
import RecallKit
import SwiftUI

struct VisualAccessSection: View {
    @Bindable var model: VisualAccessModel

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                Text("Screen images").font(.headline)
                Text(
                    "Each app is separate. Without full access, every image waits for your review. Text access is set above and doesn’t change here."
                )
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                Text(
                    "The status below is checked on this Mac and sends nothing. A test card, sent only when the app asks for one, shows the app can read images. It contains no recording. Real images an app got are listed under its session."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                ForEach(Array(VisualClientKind.allCases.enumerated()), id: \.element) {
                    index,
                    kind in
                    if index > 0 { Divider() }
                    client(kind)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }

    private func client(_ kind: VisualClientKind) -> some View {
        let status = model.status(kind)
        let entry = model.registered[kind]
        let live = model.sessions(for: kind)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(kind.displayName).font(.subheadline.bold())
                Spacer(minLength: 0)
                if model.unreadable.contains(kind) {
                    Button("Check Again") { model.checkAgain() }
                        .accessibilityLabel("Check the \(kind.displayName) image setting again")
                    Button("Turn Off Images") { model.remove(kind) }
                        .accessibilityLabel("Turn off screen images for \(kind.displayName)")
                } else if entry == nil {
                    Button("Set Up…") { model.showSetup(kind) }
                        .accessibilityLabel("Set up screen images for \(kind.displayName)")
                } else {
                    Button("Show Setup") { model.showSetup(kind) }
                        .accessibilityLabel("Show screen image setup for \(kind.displayName)")
                    Button("Turn Off Images") { model.remove(kind) }
                        .accessibilityLabel("Turn off screen images for \(kind.displayName)")
                }
            }
            Text(status.title)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if let next = status.next {
                Label(next, systemImage: "arrow.right.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let entry,
                entry.fullAccess != nil || live.contains(where: { model.state(of: $0) == .review })
            {
                Text(VisualAccessModel.fullAccessDisclosure(kind))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let grant = entry?.fullAccess {
                HStack {
                    Text("Full access: \(VisualAccessModel.label(grant) ?? "a saved launcher")")
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Review Each Image") { model.stopFullAccess(kind) }
                        .accessibilityLabel(
                            "Turn off full access and review each image for \(kind.displayName)"
                        )
                }
            }
            if let setup = model.setup, setup.kind == kind {
                setupText(kind, setup.text)
            }
            ForEach(live) { session in
                row(session)
            }
            if let notice = model.notice, notice.kind == kind {
                Text(notice.text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("\(kind.displayName): \(notice.text)")
            }
        }
    }

    private func setupText(_ kind: VisualClientKind, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(VisualAccessModel.setupHeading(kind))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Text(text)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(8)
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                .accessibilityLabel("\(kind.displayName) setup")
            HStack {
                Button("Copy \(kind.displayName) Setup") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                Button("Done") { model.closeSetup() }
            }
        }
        .padding(.leading, 8)
    }

    private func row(_ session: VisualSession) -> some View {
        let state = model.state(of: session)
        let name = "\(session.kind.displayName) session \(session.id.uuidString.prefix(8))"
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Session \(session.id.uuidString.prefix(8))").font(.caption.bold())
                if let host = session.hostLabel {
                    Text("Started by \(host)").font(.caption)
                }
                Spacer(minLength: 0)
                Button("End Session") { model.end(session) }
                    .accessibilityLabel("End \(name)")
            }
            Text(VisualAccessModel.sessionNote(state))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if state == .review, let host = session.hostLabel {
                Button("Allow Full Access") { model.allowFullAccess(session) }
                    .accessibilityLabel(
                        "Allow full image access for \(session.kind.displayName) started by \(host)"
                    )
            }
            if let hint = model.imageHints[session.id] {
                Label(hint, systemImage: "info.circle")
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
            }
            if let check = model.checks[session.id] {
                HStack(spacing: 4) {
                    Text(VisualAccessModel.checkTime(check), style: .time)
                    Text(VisualAccessModel.checkNote(check))
                }
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            }
            if let outcome = model.outcomes[session.id],
                let note = VisualAccessModel.outcomeNote(outcome.status)
            {
                HStack(spacing: 4) {
                    Text(outcome.at, style: .time)
                    Text(note)
                }
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, 8)
        .fixedSize(horizontal: false, vertical: true)
    }
}
