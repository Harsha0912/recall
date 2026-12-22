import Foundation
import RecallCore
import RecallEmbeddings

@testable import RecallKit
@testable import RecallServer
@testable import RecallStorage

func setClock(_ request: inout SearchRequest, _ now: Date) {
}

func spot(_ item: SearchItem) -> [Double] {
    switch item.source {
    case .screen(let moment): [moment.timestamp.timeIntervalSince1970, 0]
    case .audio(let record): [record.startedAt.timeIntervalSince1970, 1]
    }
}

struct Doors {
    let panel: PanelSearch
    let queries: RecallQueries
    let search: ServiceSearch
    let now: Date

    init(database: RecallDatabase, search: ServiceSearch, queries: RecallQueries, folder: URL, now: Date) {
        panel = PanelSearch(
            context: CaptureContext(
                config: RecallConfig(dataDirectory: folder),
                hardware: .heavy,
                database: database,
                mediaFiles: LazyMediaFiles(dataDirectory: folder, keyStore: ContestKeys())
            ),
            search: search
        )
        self.queries = queries
        self.search = search
        self.now = now
    }

    func people(_ question: String, _ shown: Int = 10) async throws -> [[Double]] {
        var request = SearchRequest(query: question, limit: 40)
        setClock(&request, now)
        return try await panel.results(request).items.prefix(shown).map(spot)
    }

    func scored(_ question: String) async throws -> [[Double]] {
        var request = SearchRequest(query: question, limit: 40)
        setClock(&request, now)
        return try await panel.results(request).items.prefix(10).map { spot($0) + [$0.score] }
    }

    func apps(_ question: String, _ shown: Int = 10, kind: String? = nil) async throws -> [[Double]] {
        var asked = ["q": question, "limit": "20"]
        asked["kind"] = kind
        let found = try await queries.search(
            QueryParameters(asked, now: now),
            answerLines: true,
            phrase: false,
            groupsRepeatedSpeech: true
        )
        return found.results.prefix(shown).map {
            [$0.startedAt.timeIntervalSince1970, $0.kind == .audio ? 1 : 0]
        }
    }
}
