import SwiftUI

struct TodayView: View {
    let model: TodayModel
    let act: @MainActor (MenuAction) -> Void

    var body: some View {
        VStack(spacing: 0) {
            StatusBar(state: model.state, act: act)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            if !model.state.isAway {
                capturing(CaptureLine.lines(model.state.sourceLines))
                    .padding([.horizontal, .bottom], 24)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let notice = model.notice {
            ContentUnavailableView {
                Label(notice.title, systemImage: notice.systemImage)
            } description: {
                Text(notice.message)
            }
        } else if let overview = model.overview {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header(overview)
                    sessions(overview)
                    apps(overview)
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            ProgressView("Reading today…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func header(_ overview: TodayOverview) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Today")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text(model.day, format: .dateTime.weekday(.wide).month(.wide).day())
                .foregroundStyle(.secondary)
            Label("\(TodayOverview.duration(overview.total)) recorded", systemImage: "clock")
                .foregroundStyle(.secondary)
        }
    }

    private func sessions(_ overview: TodayOverview) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(overview.sessions) { session in
                    SessionRow(session: session)
                    if session != overview.sessions.last {
                        Divider()
                    }
                }
            }
            .padding(.horizontal, 4)
        } label: {
            Label("Work sessions", systemImage: "rectangle.stack")
        }
    }

    @ViewBuilder
    private func capturing(_ lines: [CaptureLine]) -> some View {
        if !lines.isEmpty {
            GroupBox {
                Grid(
                    alignment: .leadingFirstTextBaseline,
                    horizontalSpacing: 16,
                    verticalSpacing: 6
                ) {
                    ForEach(lines, id: \.source) { line in
                        GridRow {
                            Text(line.source).fontWeight(.medium)
                            Text(line.status).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Label("What Recall is capturing", systemImage: "record.circle")
            }
        }
    }

    private func apps(_ overview: TodayOverview) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(overview.apps) { app in
                    AppTimeRow(app: app)
                }
            }
            .padding(8)
        } label: {
            Label("Time per app", systemImage: "chart.bar")
        }
    }
}

private struct StatusBar: View {
    let state: MenuState
    let act: @MainActor (MenuAction) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(state.stateLine)
            Spacer()
            if state.control.paused {
                Button("Resume") { act(.control(.resume)) }
            } else {
                Button("Pause") { act(.control(.pause)) }
            }
            Button {
                act(.copyContext)
            } label: {
                Label("Copy context for Claude", systemImage: "doc.on.clipboard")
            }
            .disabled(!state.isDatabaseOpen)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
    }

    private var color: Color {
        switch state.phase {
        case .recording: .green
        case .error, .needsPermission: .red
        case .starting, .upgrading: .secondary
        case .paused, .asleep, .away: .orange
        }
    }
}

private struct SessionRow: View {
    let session: TodayOverview.Session

    private var start: String {
        session.start.formatted(date: .omitted, time: .shortened)
    }

    private var end: String {
        session.end.formatted(date: .omitted, time: .shortened)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(start)–\(end)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 130, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.name)
                    .font(.headline)
                if !session.apps.isEmpty {
                    Text(session.apps.joined(separator: ", "))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            (["\(session.name), from \(start) to \(end)"] + session.apps).joined(separator: ", ")
        )
    }
}

private struct AppTimeRow: View {
    let app: TodayOverview.AppTime

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(app.name)
                Spacer()
                Text(TodayOverview.duration(app.seconds))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: app.fraction)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(app.name), \(TodayOverview.duration(app.seconds))")
    }
}
