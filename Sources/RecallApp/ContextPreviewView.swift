import SwiftUI

@MainActor
struct ContextPreviewView: View {
    @ObservedObject var model: ContextPreviewModel
    let copy: () -> Void
    let cancel: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var solid

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "doc.on.clipboard")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("Context for Claude").font(.headline)
                Spacer(minLength: 6)
                if let size = model.size {
                    Text(size).font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 20)
            .frame(height: 50)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if solid {
                Color(nsColor: .windowBackgroundColor)
            } else {
                Rectangle().fill(.regularMaterial)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 21, style: .continuous)
                .strokeBorder(.primary.opacity(0.16))
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView("Building the note…").controlSize(.small)
        case .failed(let reason):
            VStack(spacing: 9) {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 28))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("Context unavailable").font(.title3.weight(.semibold))
                Text(reason).foregroundStyle(.secondary).lineLimit(1).help(reason)
            }
            .padding(24)
        case .ready(let note), .copied(let note):
            ScrollView {
                Text(note)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(18)
            }
            .accessibilityLabel("Context note")
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if case .copied = model.phase {
                Label("Copied", systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.green)
                    .accessibilityLabel("Copied to the clipboard")
            } else {
                Text("Nothing is copied until you choose Copy.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Button("Cancel", action: cancel)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Cancel without copying")
            Button("Copy", action: copy)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canCopy)
                .accessibilityLabel("Copy context note")
        }
        .padding(.horizontal, 20)
        .frame(height: 48)
    }
}
