import SwiftUI

struct ReadingView: View {
    let model: ReadingModel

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
                    header
                    ForEach(overview.topics) { topic in
                        TopicBox(topic: topic)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            ProgressView("Reading your searches…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Reading")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text("What you've been reading in the last \(ReadingOverview.days) days")
                .foregroundStyle(.secondary)
        }
    }
}

private struct TopicBox: View {
    let topic: ReadingOverview.Topic

    private var lastSeen: String {
        topic.lastSeen.formatted(.relative(presentation: .named))
    }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Label(topic.searches.joined(separator: ", "), systemImage: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Searches: \(topic.searches.joined(separator: ", "))")
                ForEach(topic.pages) { page in
                    PageRow(page: page)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack(alignment: .firstTextBaseline) {
                Label(topic.title, systemImage: "book")
                    .font(.headline)
                Spacer()
                Text("Last searched \(lastSeen)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(topic.title), last searched \(lastSeen)")
        }
    }
}

private struct PageRow: View {
    let page: ReadingOverview.Page
    @Environment(\.openURL) private var openURL

    private var spent: String {
        TodayOverview.duration(page.seconds)
    }

    var body: some View {
        if let link = page.link {
            Button {
                openURL(link)
            } label: {
                row
            }
            .buttonStyle(.plain)
            .help(link.absoluteString)
            .accessibilityLabel("\(page.title), \(page.host), \(spent)")
            .accessibilityHint("Opens the page in your browser")
        } else {
            row
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(page.title), \(page.host), \(spent)")
        }
    }

    private var row: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: page.link == nil ? "doc.text" : "safari")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(page.title)
                    .foregroundStyle(page.link == nil ? Color.primary : Color.accentColor)
                Text(page.host)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(spent)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }
}
