import SwiftUI

struct TodayView: View {
    let model: TodayModel

    var body: some View {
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
                    if model.isPaused {
                        Label(TodayOverview.Notice.paused.message, systemImage: "pause.circle")
                            .foregroundStyle(.secondary)
                    }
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
