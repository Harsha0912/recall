import SwiftUI

struct HomeView: View {
    let model: HomeModel
    let act: (MenuAction) -> Void

    var body: some View {
        let state = model.state
        VStack(alignment: .leading, spacing: 24) {
            header(state)
            if let today = state.today {
                HStack(spacing: 16) {
                    tile(today.apps, one: "app used", many: "apps used")
                    tile(today.searches, one: "web search", many: "web searches")
                }
            } else {
                Text("Today’s numbers appear once Recall has saved something.")
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Button {
                    act(.openSearchPage)
                } label: {
                    Label("Search your history", systemImage: "magnifyingglass")
                }
                .buttonStyle(.borderedProminent)
                .disabled(state.isAway || state.isAsleep || state.openFailure != nil)
                Button {
                    act(.copyContext)
                } label: {
                    Label("Copy context for Claude", systemImage: "doc.on.clipboard")
                }
                .disabled(!state.isDatabaseOpen)
            }
            .controlSize(.large)
            if !state.isAway { capturing(CaptureLine.lines(state.sourceLines)) }
            Spacer(minLength: 0)
        }
        .padding(28)
        .frame(minWidth: 560, minHeight: 360, alignment: .topLeading)
    }

    private func header(_ state: MenuState) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Today").font(.largeTitle.bold())
                Text(Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Label {
                Text(state.stateLine)
            } icon: {
                Circle().fill(color(state.phase)).frame(width: 8, height: 8)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.quaternary, in: Capsule())
            if state.control.paused {
                Button("Resume") { act(.control(.resume)) }
            } else {
                Button("Pause") { act(.control(.pause)) }
            }
        }
    }

    @ViewBuilder
    private func capturing(_ lines: [CaptureLine]) -> some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("What Recall is capturing").font(.headline)
                Grid(
                    alignment: .leadingFirstTextBaseline,
                    horizontalSpacing: 16,
                    verticalSpacing: 6
                ) {
                    ForEach(lines, id: \.source) { line in
                        GridRow {
                            Text(line.source).fontWeight(.medium)
                            Text(line.status).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }

    private func tile(_ count: Int, one: String, many: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(count, format: .number)
                .font(.system(size: 34, weight: .semibold, design: .rounded))
                .monospacedDigit()
            Text(count == 1 ? one : many).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    private func color(_ phase: MenuState.Phase) -> Color {
        switch phase {
        case .recording: .green
        case .error, .needsPermission: .red
        case .starting, .upgrading: .secondary
        case .paused, .asleep, .away: .orange
        }
    }
}
