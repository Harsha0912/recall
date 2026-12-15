import SwiftUI

struct ClaudeView: View {
    let model: ClaudeModel
    let state: MenuState
    let act: @MainActor (MenuAction) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("What Claude sees")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text(
                        "When Claude asks what you're working on, Recall sends this short note: what you did in the last 30 minutes, recent work sessions and what you've been reading."
                    )
                    .foregroundStyle(.secondary)
                }
                GroupBox {
                    note.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    HStack {
                        Label("Current context", systemImage: "text.alignleft")
                        Spacer()
                        if let note = model.note, !state.isAway {
                            Text("\(note.utf8.count) bytes")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                HStack(spacing: 12) {
                    Button {
                        act(.copyContext)
                        model.refresh()
                    } label: {
                        Label("Copy for any chat", systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!state.isDatabaseOpen || state.isAway)
                    Button("Refresh") { model.refresh() }
                        .disabled(state.isAway)
                    Spacer()
                    Button("Manage AI apps…") { act(.openAIApps) }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: [state.isDatabaseOpen, state.isAway]) {
            if state.isAway { model.clear() } else { model.refresh() }
        }
    }

    @ViewBuilder
    private var note: some View {
        if state.isAway {
            Text("Hidden while the screen is locked.").foregroundStyle(.secondary)
        } else if model.failed {
            Text("Recall couldn’t read the current context. Try Refresh.")
                .foregroundStyle(.secondary)
        } else if let note = model.note {
            Text(note)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
        } else if state.isDatabaseOpen {
            ProgressView().controlSize(.small)
        } else {
            Text("Recall’s history isn’t open yet.").foregroundStyle(.secondary)
        }
    }
}
