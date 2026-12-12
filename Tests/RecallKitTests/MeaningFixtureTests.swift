import Foundation
import RecallCore
import RecallEmbeddings
import RecallStorage
import Testing

@testable import RecallKit

private let fixtureOutput = ProcessInfo.processInfo.environment["RECALL_MEANING_FIXTURE"]

private let stewPage = """
    Weeknight Recipes
    Home  Recipes  Meal plans  Newsletter  Sign in
    We use cookies to remember your settings. Accept all  Manage
    Saved recipes (12)
    Lemon pound cake with a sugar glaze, ready in 70 minutes.
    Overnight oats with chia and berries for busy mornings.
    Beef stew: brown the chuck, add carrots, potatoes and onions, and simmer for two hours until tender.
    Iced coffee concentrate that keeps a week in the fridge.
    Comments (48)  Share  Print  Jump to recipe
    Subscribe for one new recipe every Friday.
    """

private let longStewPage =
    (0..<220).map {
        "Section \($0). The licensee shall keep account records under clause \($0) of this agreement."
    }
    .joined(separator: "\n") + "\n" + stewPage

private let finderRow = """
    Downloads
    Name  Date Modified  Size  Kind
    IMG_4021.HEIC  invoice_march.pdf  Screenshot 2026-11-02 at 10.14.33.png  budget-v3.xlsx
    notes.txt  Archive.zip  meeting-agenda.docx  family-photos-2025  setup.pkg
    """

private let queries = [
    "a hot meal of meat and vegetables",
    "slow cooked beef dinner",
]

@Test(.enabled(if: fixtureOutput != nil))
func aSentenceAboutStewRanksAboveARowOfFileNamesForAHotMeal() async throws {
    guard #available(macOS 15.0, *) else { return }
    let model = EmbeddingModel.bgeSmallEnglish
    let engine = HuggingFaceEmbeddingEngine(model: model, folder: ModelFolder.standard())
    let fixture = try MeaningFixture()
    let stew = try fixture.addMoment(stewPage, app: "Safari", title: "Weeknight Recipes")
    let longStew = try fixture.addMoment(
        longStewPage,
        app: "Safari",
        title: "Weeknight Recipes, comments",
        minutes: 3
    )
    let finder = try fixture.addMoment(finderRow, app: "Finder", title: "Downloads", minutes: 1)
    try fixture.addMoment(
        "Quarterly budget review moved to Thursday at 3 pm. Bring the vendor list.",
        app: "Mail",
        title: "Inbox",
        minutes: 2
    )
    try await EmbeddingIndexer(database: fixture.database, engine: engine, battery: .never)
        .indexAll(now: { MeaningFixture.start.addingTimeInterval(86_400) })
    let service = SearchService(database: fixture.database, engine: engine)

    var report: [String: Any] = [:]
    for query in queries {
        let hybrid = try await service.search(SearchRequest(query: query))
        let order = hybrid.items.map(\.text)
        let stewRank = try #require(order.firstIndex(of: stew.text))
        let finderRank = order.firstIndex(of: finder.text) ?? order.count
        #expect(stewRank < finderRank, "\(query)")
        let longRank = order.firstIndex(of: longStew.text) ?? order.count
        #expect(longRank < finderRank, "\(query), long page")
        let longItem = try #require(hybrid.items.first { $0.text == longStew.text })
        #expect(longItem.snippet.contains("Beef stew"), "\(query), long page snippet")
        let vector = try #require(try await engine.embed([query], as: .query).first)
        report[query] = [
            "hybridOrder": hybrid.items.map(\.source.appLabel),
            "stewBest": try await best(stew, query: vector, engine: engine, old: false),
            "finderBest": try await best(finder, query: vector, engine: engine, old: false),
            "stewBestOldChunker": try await best(stew, query: vector, engine: engine, old: true),
            "longStewBest": try await best(longStew, query: vector, engine: engine, old: false),
            "longStewBestOldChunker": try await best(
                longStew,
                query: vector,
                engine: engine,
                old: true
            ),
            "longStewChunks": EmbeddingText.chunks(of: longStew, maxCharacters: 1_200).count,
            "finderBestOldChunker": try await best(
                finder,
                query: vector,
                engine: engine,
                old: true
            ),
        ]
    }
    let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
    try data.write(to: URL(fileURLWithPath: try #require(fixtureOutput)))
}

private func best(
    _ moment: Moment,
    query: [Float],
    engine: any EmbeddingEngine,
    old: Bool
) async throws -> Double {
    let chunks: [String]
    if old {
        let header = "\(moment.appName) | \(moment.windowTitle)"
        let room = max(engine.maxCharacters - header.count - 1, engine.maxCharacters / 2)
        chunks = TextChunker(maxCharacters: room, overlap: min(200, room / 4))
            .chunks(of: moment.text).map { header + "\n" + $0 }
    } else {
        chunks = EmbeddingText.chunks(of: moment, maxCharacters: engine.maxCharacters)
    }
    let vectors = try await engine.embed(chunks, as: .document)
    let scores = vectors.map { Double(VectorMath.dot($0, query)) }
    return ((scores.max() ?? 0) * 1_000).rounded() / 1_000
}

extension SearchItem.Source {
    fileprivate var appLabel: String {
        switch self {
        case .screen(let moment): moment.appName
        case .audio: "audio"
        }
    }
}
