import SwiftUI

struct ClaudeView: View {
    let model: ClaudeModel

    var body: some View {
        if let notice = model.notice {
            ContentUnavailableView {
                Label(notice.title, systemImage: notice.systemImage)
            } description: {
                Text(notice.message)
            } actions: {
                if notice == .neverConnected {
                    connectButton
                        .buttonStyle(.borderedProminent)
                }
            }
        } else if let overview = model.overview {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header(overview)
                    requests(overview)
                    Label(
                        "Recall counts each kind of question and how much text it sent. "
                            + "It does not keep a copy of what Claude read.",
                        systemImage: "lock"
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            ProgressView("Reading what Claude asked…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var connectButton: some View {
        Button("Connect to Claude Code…") { model.connect() }
    }

    private func header(_ overview: ClaudeOverview) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("What Claude saw")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text(model.day, format: .dateTime.weekday(.wide).month(.wide).day())
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline) {
                Label(
                    "\(overview.client) last connected "
                        + overview.connectedAt.formatted(date: .abbreviated, time: .shortened),
                    systemImage: "checkmark.circle"
                )
                .foregroundStyle(.secondary)
                Spacer()
                connectButton
            }
        }
    }

    @ViewBuilder
    private func requests(_ overview: ClaudeOverview) -> some View {
        if let summary = overview.summary {
            GroupBox {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(overview.tools) { use in
                        ToolUseRow(use: use)
                        if use != overview.tools.last {
                            Divider()
                        }
                    }
                }
                .padding(.horizontal, 4)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Label(summary, systemImage: "text.bubble")
                    if let last = overview.lastAskedAt {
                        Text("Last asked at \(last.formatted(date: .omitted, time: .shortened))")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } else {
            ContentUnavailableView {
                Label("Claude has not asked anything today", systemImage: "text.bubble")
            } description: {
                Text("When Claude asks Recall about your day, each question shows up here.")
            }
        }
    }
}

private struct ToolUseRow: View {
    let use: ClaudeOverview.ToolUse

    private var detail: String {
        "\(ClaudeOverview.times(use.calls)), \(ClaudeOverview.size(use.bytes))"
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(use.title)
                .font(.headline)
            Spacer(minLength: 0)
            Text(detail)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(use.title), \(detail)")
    }
}
