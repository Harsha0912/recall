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
                    "A session must pair before it can ask. Pairing covers one session. You still approve every image in Recall."
                )
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                ForEach(VisualClientKind.allCases, id: \.self) { kind in
                    client(kind)
                }
                if let setup = model.setup {
                    setupText(setup.kind, setup.text)
                }
                Divider()
                pairing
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
                Button("Set Up…") { model.register(kind) }
                    .accessibilityLabel("Set up screen images for \(kind.displayName)")
            } else {
                Button("Show Setup") { model.register(kind) }
                    .accessibilityLabel("Show screen image setup for \(kind.displayName)")
                Button("Remove") { model.remove(kind) }
                    .accessibilityLabel("Remove screen images for \(kind.displayName)")
            }
        }
    }

    private func setupText(_ kind: VisualClientKind, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(
                kind == .t3
                    ? "Add this MCP server in T3 Code, scoped to one project:"
                    : "Run this once in Terminal:"
            )
            .font(.callout)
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

    private var pairing: some View {
        HStack {
            TextField("Code from the chat", text: $model.code)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .onSubmit { model.pair() }
                .accessibilityLabel("Pairing code from the chat")
            Button("Pair") { model.pair() }
                .disabled(!model.canPair)
        }
    }

    private func row(_ session: VisualSession) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(session.kind.displayName) session").font(.subheadline.bold())
                Text(
                    "Named by your \(session.kind.displayName) setup. \(session.hostLabel)"
                )
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                Text(session.stateLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Button(session.pendingCode == nil ? "Revoke" : "Refuse") { model.end(session) }
                .accessibilityLabel("End \(session.kind.displayName) session")
        }
    }
}
