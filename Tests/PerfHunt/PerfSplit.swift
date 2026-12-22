import Foundation
import RecallCore
import RecallEmbeddings
@testable import RecallKit
import RecallServer

@testable import RecallStorage

struct PerfSplit {
    let folder: URL
    let database: RecallDatabase

    init(_ folder: URL) throws {
        self.folder = folder
        database = try Perf.open(folder)
    }

    static let rules = ShareFilter(
        bundleIDs: ["test.Hidden", "test.Slack"],
        hosts: ["bank.example", "mail.example"]
    )

    func middle(_ name: String, _ body: () async throws -> String) async throws {
        var times: [Double] = []
        var result = ""
        let cpu = Self.cpu()
        for _ in 0..<6 {
            let start = ContinuousClock.now
            result = try await body()
            times.append((ContinuousClock.now - start) / .milliseconds(1))
        }
        let used = (Self.cpu() - cpu) / 6
        let later = times.dropFirst().sorted()
        print(
            String(
                format: "OP\t%@\t%.1f\t%.1f\t%.1f\t%.1f\t%@",
                name as NSString,
                times[0],
                later[later.count / 2],
                later[0],
                later[later.count - 1],
                result as NSString
            )
        )
        print(
            String(format: "OP\t%@, CPU\t%.1f\t%.1f\t0\t0\t", name as NSString, used, used)
        )
    }

    static func cpu() -> Double {
        var use = rusage()
        getrusage(RUSAGE_SELF, &use)
        return Double(use.ru_utime.tv_sec + use.ru_stime.tv_sec) * 1_000
            + Double(use.ru_utime.tv_usec + use.ru_stime.tv_usec) / 1_000
    }

    enum Depth: Int { case row, blob, decode, dot }

    func scan(
        _ columns: String,
        from: String,
        shown: String = "1",
        _ depth: Depth
    ) throws -> String {
        let raw = database.database
        let query = PerfText.vector(seed: 4)
        var after: Int64 = 0
        var rows = 0
        var bytes = 0
        var best: Float = -2
        while true {
            let page: [[Float]] = try raw.locked {
                let statement = try raw.prepare(
                    """
                    SELECT \(columns) FROM \(from)
                    WHERE \(from.hasPrefix("embedding_vectors") ? "e.id" : "e.rowid") > ?1 AND \(shown) ORDER BY 1 LIMIT 512
                    """
                )
                try statement.bind(after, at: 1)
                var page: [[Float]] = []
                var count = 0
                while try statement.step() {
                    after = statement.int64(at: 0)
                    count += 1
                    guard depth != .row else { continue }
                    let blob = statement.data(at: 1)
                    bytes += blob.count
                    if depth.rawValue >= Depth.decode.rawValue {
                        page.append(VectorBlob.decode(blob))
                    }
                }
                rows += count
                if count < 512 { after = -1 }
                return page
            }
            if depth == .dot {
                for vector in page where vector.count == query.count {
                    best = max(best, VectorMath.dot(vector, query))
                }
            }
            if after < 0 { return "\(rows) rows \(bytes / 1_048_576) MB" }
        }
    }

    func run() async throws {
        let hidden = database.hiding(Self.rules)
        let engine = PerfEngine()
        func service(_ database: RecallDatabase) -> any SearchProviding {
            ServiceSearch(database: database, engine: engine)
        }
        let kept = ServiceSearch(database: database, engine: engine)
        func ask(_ search: any SearchProviding, _ mode: SearchMode, _ kind: SearchKind = .all)
            async throws -> String
        {
            let reply = try await search.search(
                SearchRequest(query: "\(Ops.medium) \(Ops.rare)", mode: mode, kind: kind, limit: 10)
            )
            let text = reply.results.map { "\($0.startedAt.timeIntervalSince1970)\($0.snippet)" }
            return "\(text.count):\(TextBlocks.hash(text.joined()))"
        }
        for (name, view) in [("nothing hidden", database), ("hide rules", hidden)] {
            try await middle("\(name): words only") { try await ask(service(view), .keyword) }
            try await middle("\(name): meaning only") { try await ask(service(view), .meaning) }
            try await middle("\(name): both") { try await ask(service(view), .hybrid) }
            try await middle("\(name): meaning, speech only") {
                try await ask(service(view), .meaning, .audio)
            }
        }
        try await middle("one search kept open: both") { try await ask(kept, .hybrid) }
        let query = PerfText.vector(seed: 4)
        for (name, view) in [("nothing hidden", database), ("hide rules", hidden)] {
            let search = MeaningSearch(store: view.embeddings, model: PerfEngine.model)
            var found: [MeaningSearch.Match] = []
            try await middle("\(name): find nearest screens") {
                found = try search.nearestMoments(to: query, filter: VectorFilter(), limit: 30)
                return "\(found.map(\.ownerID).hashValue == 0 ? 0 : found.count)"
            }
            try await middle("\(name): after the match, read the moments") {
                "\(try view.moments.moments(rowIDs: found.map(\.ownerID)).count)"
            }
            let shown = try Array(view.moments.moments(rowIDs: found.map(\.ownerID)).values)
            try await middle("\(name): after the match, repeated lines") {
                "\(try EmbeddingIndexer.chromeByApp(for: shown, moments: view.moments).count)"
            }
        }
        let links = "moment_embeddings AS e"
        let shared = links + " LEFT JOIN embedding_vectors AS v ON v.id = e.vector_id"
        let joined =
            "moment_embeddings AS e JOIN moments AS m ON m.rowid = e.moment_rowid"
            + " LEFT JOIN embedding_vectors AS v ON v.id = e.vector_id"
        let rule = try HiddenFunction.shownSQL(Self.rules, table: "m.")
        let vector = "e.rowid, coalesce(v.vector, e.vector)"
        try await middle("step 1: walk the list of chunks") {
            try scan("e.rowid", from: links, .row)
        }
        try await middle("step 2: and look up each moment") {
            try scan(
                "e.rowid, m.timestamp",
                from: "moment_embeddings AS e JOIN moments AS m ON m.rowid = e.moment_rowid",
                shown: "m.timestamp > 0",
                .row
            )
        }
        try await middle("step 3: and check the hide rules") {
            try scan(
                "e.rowid, m.timestamp",
                from: "moment_embeddings AS e JOIN moments AS m ON m.rowid = e.moment_rowid",
                shown: rule,
                .row
            )
        }
        try await middle("step 4: chunks and vectors, no moments") {
            try scan(vector, from: shared, .blob)
        }
        try await middle("step 5: moments and vectors, copied out") {
            try scan(vector, from: joined, shown: "m.timestamp > 0", .blob)
        }
        try await middle("step 6: and turned into numbers") {
            try scan(vector, from: joined, shown: "m.timestamp > 0", .decode)
        }
        try await middle("step 7: and compared") {
            try scan(vector, from: joined, shown: "m.timestamp > 0", .dot)
        }
        try await middle("vectors read straight through, copied out") {
            try scan("e.id, e.vector", from: "embedding_vectors AS e", .blob)
        }
        try await middle("vectors read straight through and compared") {
            try scan("e.id, e.vector", from: "embedding_vectors AS e", .dot)
        }
    }
}
