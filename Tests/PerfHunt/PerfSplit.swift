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

    func lists() async throws {
        let words = PerfText.words
        let starts = ["ka", "lo", "mi", "ra", "te", "vo", "sh", "br", "de", "po", "k", "l", "m", "r", "t"]
        let kinds: [(String, [String])] = [
            ("one and two letters", starts),
            ("three letters", starts.prefix(10).map { $0 + "l" }),
            ("common words", (0..<12).map { words[$0 * 3] }),
            ("less common words", (0..<12).map { words[300 + $0 * 41] }),
            ("rare words", (0..<12).map { words[9_000 + $0 * 911] }),
            ("two words", (0..<12).map { "\(words[60 + $0 * 7]) \(words[140 + $0 * 11])" }),
            ("a word and two letters", starts.prefix(10).map { "\(words[66]) \($0)" }),
            ("five words, one wrong", (0..<6).map { "\(words[20 + $0]) \(words[90 + $0]) zzqx \(words[300 + $0])" }),
        ]
        let last = try database.moments.recentMoments(
            from: .distantPast,
            to: .distantFuture,
            limit: 5
        ).map(\.timestamp).max()!.addingTimeInterval(120)
        try addRepeats(words, before: last)
        let repeated = ["garden studio", "garden", "caf\u{E9}", "cafe", "\u{5EAD}", "budget 500", "ga"]
        let hidden = database.hiding(Self.rules)
        for (place, source) in [("own", database), ("hidden", hidden)] {
            let panel = Perf.panel(source, folder)
            let queries = RecallQueries(
                database: source,
                searcher: ServiceSearch(database: source, engine: PerfEngine()),
                control: RecordingControl(dataDirectory: folder),
                dataDirectory: folder
            )
            for (name, list) in kinds + [("repeated pages", repeated)] {
                for mode in [SearchMode.hybrid, .keyword] {
                    var rows: [String] = []
                    for query in list {
                        var request = SearchRequest(query: query, mode: mode, limit: 40)
                        request.askedAt = last
                        var page = try await panel.page(request)
                        for depth in 0..<4 {
                            rows += page.items.map { "\(depth) \($0.rowKey) \($0.similar) \($0.snippet)" }
                            rows += page.similar.map { "\($0.key) \($0.value)" }.sorted()
                            guard let next = page.next, depth < 3 else { break }
                            page = try await panel.page(after: next)
                        }
                    }
                    Self.report("\(place), Quick Search, \(mode), \(name)", rows)
                    rows = []
                    for query in list {
                        for limit in ["10", "20"] {
                            let reply = try await queries.search(
                                QueryParameters(
                                    ["q": query, "limit": limit, "mode": mode.rawValue],
                                    now: last
                                )
                            )
                            rows += reply.results.map {
                                "\($0.kind) \($0.startedAt.timeIntervalSince1970) \($0.snippet)"
                            }
                        }
                    }
                    Self.report("\(place), AI app, \(mode), \(name)", rows)
                }
            }
        }
    }

    private func addRepeats(_ words: [String], before last: Date) throws {
        let endings = [
            "ready, today", "ready today", "ready  today.", "Ready\u{A0}today", "ready: today",
            "caf\u{E9} budget 500", "cafe\u{301} budget 500", "cafe budget 500", "budget 501",
            "\u{5EAD}\u{306E}\u{8A2D}\u{8A08}", "\u{5EAD}\u{306E}\u{5199}\u{771F}", "",
        ]
        for index in 0..<960 {
            let page = index % 24
            let body = (0..<14).map { "garden studio line \($0) \(words[page * 14 + $0])" }
            let app = ["Safari", "Slack", "Hidden", "Notes"][page % 4]
            let time = last.addingTimeInterval(-60 - Double(960 - index) * (page < 12 ? 40 : 1_900))
            try database.moments.insert(
                Moment(
                    id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))!,
                    timestamp: time,
                    appName: app,
                    bundleID: "test.\(app)",
                    windowTitle: "Page \(page)",
                    url: app == "Safari" ? "https://example.test/\(page)" : nil,
                    text: (body + [endings[(index / 24) % endings.count]]).joined(separator: "\n"),
                    source: .accessibility,
                    updatedAt: time.addingTimeInterval(20)
                )
            )
        }
    }

    private static func report(_ name: String, _ rows: [String]) {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in rows.joined(separator: "\n").utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
        }
        print("OP\t\(name)\t0\t0\t0\t0\t\(rows.count) rows \(String(hash, radix: 16))")
    }

    func names() async throws {
        let words = PerfText.words
        let kinds: [(String, [String])] = [
            ("common word", (0..<10).map { words[5 + $0 * 3] }),
            ("less common word", (0..<10).map { words[400 + $0 * 37] }),
            ("two letters", ["ka", "lo", "mi", "ra", "te", "vo", "sh", "br", "de", "po"]),
            ("a word and two letters", (0..<10).map { "\(words[60 + $0 * 7]) ka" }),
            ("two words", (0..<10).map { "\(words[60 + $0 * 7]) \(words[140 + $0 * 11])" }),
        ]
        let panel = Perf.panel(database, folder)
        let queries = RecallQueries(
            database: database,
            searcher: ServiceSearch(database: database, engine: PerfEngine()),
            control: RecordingControl(dataDirectory: folder),
            dataDirectory: folder
        )
        _ = try await panel.page(SearchRequest(query: words[33], limit: 40))
        for (name, list) in kinds {
            for people in [true, false] {
                var times: [Double] = []
                var found = 0
                for query in list + list {
                    let start = ContinuousClock.now
                    if people {
                        found += try await panel.page(SearchRequest(query: query, limit: 40))
                            .items.count
                    } else {
                        found += try await queries.search(
                            QueryParameters(["q": query, "limit": "10"])
                        ).results.count
                    }
                    times.append((ContinuousClock.now - start) / .milliseconds(1))
                }
                let sorted = times.sorted()
                print(
                    String(
                        format: "OP\t%@\t%.1f\t%.1f\t%.1f\t%.1f\t%d found",
                        "\(name), \(people ? "Quick Search" : "AI app")" as NSString,
                        sorted[sorted.count * 9 / 10],
                        sorted[sorted.count / 2],
                        sorted[0],
                        sorted[sorted.count - 1],
                        found
                    )
                )
            }
        }
    }

    func questions() async throws {
        let words = PerfText.words
        func slip(_ word: String) -> String {
            var letters = Array(word)
            letters.remove(at: letters.count / 2)
            return String(letters)
        }
        let kinds: [(String, [String])] = [
            ("one common word", (0..<10).map { words[5 + $0 * 3] }),
            ("two words that match", (0..<10).map { "\(words[60 + $0 * 7]) \(words[140 + $0 * 11])" }),
            (
                "five words, one wrong",
                (0..<10).map {
                    "\(words[20 + $0]) \(words[90 + $0 * 5]) \(words[300 + $0 * 9]) zzqx\($0) "
                        + words[700 + $0 * 17]
                }
            ),
            ("one misspelled word", (0..<10).map { slip(words[60 + $0 * 7]) }),
            (
                "five words, two misspelled",
                (0..<10).map {
                    "\(words[20 + $0]) \(slip(words[90 + $0 * 5])) \(words[300 + $0 * 9]) "
                        + "\(slip(words[400 + $0 * 13])) \(words[700 + $0 * 17])"
                }
            ),
        ]
        let search = ServiceSearch(database: database, engine: PerfEngine())
        _ = try await search.search(SearchRequest(query: words[33], limit: 10))
        for limit in [10, 40] {
            for (name, queries) in kinds {
                var times: [Double] = []
                var found = 0
                let cpu = Self.cpu()
                for query in queries + queries {
                    let start = ContinuousClock.now
                    let reply = try await search.search(SearchRequest(query: query, limit: limit))
                    times.append((ContinuousClock.now - start) / .milliseconds(1))
                    found += reply.results.count
                }
                let used = (Self.cpu() - cpu) / Double(times.count)
                let sorted = times.sorted()
                let title = "\(name), \(limit) results"
                print(
                    String(
                        format: "OP\t%@\t%.1f\t%.1f\t%.1f\t%.1f\t",
                        title as NSString,
                        sorted[sorted.count * 9 / 10],
                        sorted[sorted.count / 2],
                        sorted[0],
                        sorted[sorted.count - 1]
                    )
                )
                print(
                    String(
                        format: "OP\t%@, CPU\t%.1f\t%.1f\t0\t0\t",
                        title as NSString,
                        used,
                        used
                    )
                )
                print("FOUND\t\(title)\t\(found)")
            }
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
