import Foundation
import RecallKit

struct ReadingOverview: Equatable {
    struct Topic: Equatable, Identifiable {
        var title: String
        var searches: [String]
        var lastSeen: Date
        var pages: [Page]

        var id: String { title }
    }

    struct Page: Equatable, Identifiable {
        var title: String
        var host: String
        var link: URL?
        var seconds: TimeInterval

        var id: [String] { [title, host] }
    }

    enum Notice: Equatable {
        case closed
        case unreadable
        case noSearches

        var title: String {
            switch self {
            case .closed: "Your history is not open"
            case .unreadable: "Recall could not read your searches"
            case .noSearches: "No web searches in the last \(ReadingOverview.days) days"
            }
        }

        var message: String {
            switch self {
            case .closed:
                "Recall opens your history when it starts. If the Recall menu shows a problem, choose Retry there."
            case .unreadable:
                "Close this window and open it again. If it keeps happening, check the Recall menu."
            case .noSearches:
                "Recall groups your web searches into topics, with the pages you read after them. Search the web, and your topics show up here."
            }
        }

        var systemImage: String {
            switch self {
            case .closed: "lock"
            case .unreadable: "exclamationmark.triangle"
            case .noSearches: "book"
            }
        }
    }

    static let days = 7
    static let topicLimit = 10

    var topics: [Topic]

    init(clusters: [ReadingCluster]) {
        topics = clusters.map { cluster in
            Topic(
                title: cluster.label,
                searches: cluster.queries,
                lastSeen: cluster.lastSearched,
                pages: cluster.pages.map { page in
                    Page(
                        title: page.title,
                        host: page.host,
                        link: Self.link(page.url),
                        seconds: page.visits.reduce(0.0) { $0 + max(0, $1.dwell) }
                    )
                }
            )
        }
    }

    static func notice(isOpen: Bool, failed: Bool, overview: ReadingOverview?) -> Notice? {
        guard isOpen else { return .closed }
        if failed { return .unreadable }
        guard let overview, overview.topics.isEmpty else { return nil }
        return .noSearches
    }

    static func link(_ address: String) -> URL? {
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https", url.host?.isEmpty == false
        else {
            return nil
        }
        return url
    }
}
