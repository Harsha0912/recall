import AppKit
import RecallKit
import SwiftUI

struct VisualAccessSection: View {
    @Bindable var model: VisualAccessModel

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Text("Screen images").font(.headline)
                Text(
                    "Choose full image access once for a connected app to skip previews. All sessions using that setup and signed launcher can then read recorded screens, including visible secrets, and send them to a model provider."
                )
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                ForEach(VisualClientKind.allCases, id: \.self) { kind in
                    client(kind)
                    if let entry = model.registered[kind] {
                        if let grant = entry.fullAccess {
                            let label = ShareRecipient.signed("\(grant.identifier) (\(grant.team))")
                            HStack {
                                Text("Full image access for \(label ?? "a saved launcher")")
                                    .font(.caption)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                Button("Turn Off Full Access") { model.stopFullAccess(entry) }
                                    .accessibilityLabel(
                                        "Turn off full image access for \(kind.displayName)"
                                    )
                            }
                        } else if !model.sessions.contains(where: { $0.kind == kind }) {
                            Text("Connect a session to allow full image access.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if let setup = model.setup {
                    setupText(setup.kind, setup.text)
                }
                if !model.sessions.isEmpty { Divider() }
                ForEach(model.sessions) { session in
                    row(session)
                }
                if let message = model.message {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }

    private func client(_ kind: VisualClientKind) -> some View {
        HStack {
            Text(kind.displayName)
            Text(model.registered[kind] == nil ? "Not set up" : "Set up")
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if model.registered[kind] == nil {
                Button("Set Up…") { model.showSetup(kind) }
                    .accessibilityLabel("Set up screen images for \(kind.displayName)")
            } else {
                Button("Show Setup") { model.showSetup(kind) }
                    .accessibilityLabel("Show screen image setup for \(kind.displayName)")
                Button("Remove") { model.remove(kind) }
                    .accessibilityLabel("Remove screen images for \(kind.displayName)")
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
            HStack {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                Button("Done") { model.closeSetup() }
            }
        }
    }

    private func row(_ session: VisualSession) -> some View {
        let grant = model.registered[session.kind]?.fullAccess
        let allowed =
            grant?.team == session.launcher.team && grant?.identifier == session.launcher.identifier
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(session.kind.displayName) · Session \(session.id.uuidString.prefix(8))")
                    .font(.subheadline.bold())
                Spacer()
                Button("End Session") { model.end(session) }
                    .accessibilityLabel(
                        "End \(session.kind.displayName) session \(session.id.uuidString.prefix(8))"
                    )
            }
            if let host = session.hostLabel {
                Text("Started by \(host)").font(.caption)
                if grant == nil {
                    Button("Allow Full Image Access") { model.allowFullAccess(session) }
                        .accessibilityLabel(
                            "Allow full image access for \(session.kind.displayName) started by \(host)"
                        )
                } else {
                    Text(
                        allowed
                            ? "Full image access" : "Different launcher. Image requests blocked."
                    )
                    .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("Recall can’t show the signed launcher. Image access is unavailable.")
                    .font(.caption)
            }
            if let hint = model.imageHints[session.id] {
                Label(hint, systemImage: "info.circle")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
