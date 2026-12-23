import Foundation
import RecallCore
@testable import RecallKit

@testable import RecallStorage

enum PerfDated {
    static func run(_ folder: URL) async throws {
        let whole = try Perf.open(folder)
        let clock = ContinuousClock()
        let now = Date()
        try whole.database.execute(
            """
            INSERT OR IGNORE INTO moment_embeddings (moment_rowid, model, chunk, vector, vector_id)
            SELECT moment_rowid, 'another model', chunk, vector, vector_id
            FROM moment_embeddings WHERE rowid % 3 = 0
            """
        )
        let edge = try whole.database.prepare(
            "SELECT timestamp FROM moments ORDER BY timestamp LIMIT 1 OFFSET ?"
        )
        func time(_ place: Int) throws -> Date {
            try edge.reset()
            try edge.bind(place, at: 1)
            let isThere = try edge.step()
            precondition(isThere)
            return edge.date(at: 0)
        }
        let count = try whole.moments.count()
        let ranges: [(String, Date?, Date?)] = [
            ("no date", nil, nil), ("until now", nil, now),
            ("everything", .distantPast, .distantFuture),
            ("one hour", now.addingTimeInterval(-3_600), now),
            ("one day", now.addingTimeInterval(-86_400), now),
            ("last week", now.addingTimeInterval(-7 * 86_400), now),
            ("no moments", now.addingTimeInterval(86_400), now.addingTimeInterval(172_800)),
            ("on the edges", try time(count / 4), try time(count / 2)),
        ]
        let views = [
            ("nothing hidden", whole),
            (
                "app and site hidden",
                whole.hiding(ShareFilter(bundleIDs: ["test.Slack"], hosts: ["example.test"]))
            ),
        ]
        for (label, view) in views {
            let search = MeaningSearch(store: view.embeddings, model: PerfEngine.model)
            let service = SearchService(database: view, engine: PerfEngine())
            for (name, since, until) in ranges {
                let filter = VectorFilter(since: since, until: until)
                var fast: [Double] = []
                var slow: [Double] = []
                var all: [Double] = []
                var list: [Double] = []
                var size = 0
                for round in 0..<8 {
                    let words = PerfText.vector(seed: UInt64(99 + round))
                    var found: [[MeaningSearch.Match]] = [[], []]
                    for turn in [round % 2, 1 - round % 2] {
                        let spent = try clock.measure {
                            if turn == 0 {
                                found[0] =
                                    try search.nearestMoments(to: words, filter: filter, limit: 80)
                                    + search.nearestTranscripts(
                                        to: words, filter: filter, limit: 80)
                            } else {
                                found[1] =
                                    try search.nearestOneByOne(
                                        .moment, to: words, filter: filter, limit: 80)
                                    + search.nearestOneByOne(
                                        .transcript, to: words, filter: filter, limit: 80)
                            }
                        }
                        if round > 0 {
                            if turn == 0 { fast.append(ms(spent)) } else { slow.append(ms(spent)) }
                        }
                    }
                    precondition(found[0] == found[1], "DIFFERENT \(label) \(name)")
                    size = found[0].count
                    let listed = try clock.measure {
                        _ = try view.embeddings.owners(.moment, since: since, until: until)
                    }
                    var request = SearchRequest(query: "kalo mira tenvo", limit: 20)
                    request.since = since
                    request.until = until
                    let started = clock.now
                    _ = try await service.search(request)
                    if round > 0 {
                        all.append(ms(clock.now - started))
                        list.append(ms(listed))
                    }
                }
                print(
                    "DATED \(label) | \(name) | vectors now \(middle(fast)) before \(middle(slow))",
                    "| time list \(middle(list)) | whole search \(middle(all)) ms",
                    "| same results in 8 of 8, \(size) found"
                )
            }
            PerfMemory.report("dated \(label)")
        }
    }

    private static func ms(_ spent: Duration) -> Double {
        Double(spent.components.seconds) * 1_000
            + Double(spent.components.attoseconds) / 1_000_000_000_000_000
    }

    private static func middle(_ values: [Double]) -> String {
        String(format: "%.0f", values.sorted()[values.count / 2])
    }
}
