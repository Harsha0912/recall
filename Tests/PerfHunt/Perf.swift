import AppKit
import CryptoKit
import Foundation
import RecallCore
@testable import RecallKit
import RecallServer
import SQLCipher

@testable import RecallStorage

@main
struct Perf {
    static let arguments = CommandLine.arguments
    static let folder = URL(fileURLWithPath: arguments[2])

    static func main() async throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        precondition(folder.path.contains("recallperf"))
        switch arguments[1] {
        case "gen":
            try PerfHistory.generate(
                in: folder,
                days: Int(arguments[3])!,
                perDay: Int(arguments[4])!,
                live: 400
            )
        case "ops":
            try await Ops(folder).all()
            PerfMemory.report("ops")
        case "plans": try await Ops(folder).plans()
        case "memory": try await Ops(folder).memory()
        case "blocked": try await Ops(folder).blocked()
        case "delete": try Clean(folder).deleteRecent()
        case "retain": try Clean(folder).retain()
        case "chunk": try Clean(folder).chunked(pages: Int(arguments[3])!)
        case "erasing": try Clean(folder).erasing()
        case "residue": try Clean(folder).residue()
        case "sample": try await Ops(folder).sample(arguments[3], into: arguments[4])
        case "typing": try await Ops(folder).typing()
        case "model":
            guard #available(macOS 15.0, *) else { fatalError("needs macOS 15") }
            try await PerfModel.run(in: folder)
        case "speech":
            guard #available(macOS 15.0, *) else { fatalError("needs macOS 15") }
            try await PerfModel.speech(in: folder)
        case "scans": try await Opens(folder).scans()
        case "opens": try await Opens(folder).run()
        case "full":
            try Full(folder: folder, hours: Double(arguments[3])!, journal: arguments[4]).run()
        case "ui": await PerfWindow(folder).run()
        case "questions":
            try await PerfSplit(folder).questions()
            PerfMemory.report("questions")
        case "lists": try await PerfSplit(folder).lists()
        case "hidden": try await PerfHidden(folder).run()
        case "names":
            try await PerfSplit(folder).names()
            PerfMemory.report("names")
        case "split": try await PerfSplit(folder).run()
        case "sentence":
            await PerfTyping(folder).measure()
            PerfMemory.report("sentence")
        case "idle": try await PerfTyping(folder).idle(until: Double(arguments[3])!)
        case "film": try await PerfTyping(folder).film(to: arguments[3])
        case "live":
            await PerfLive(folder).run()
            PerfMemory.report("live")
        default: fatalError("unknown command")
        }
    }

    static func open(_ folder: URL) throws -> RecallDatabase {
        let database = try RecallDatabase.open(in: folder, keyStore: PerfKeys())
        if let pages = ProcessInfo.processInfo.environment["PERF_CACHE"] {
            try database.database.execute("PRAGMA cache_size = \(pages)")
        }
        return database
    }

    static func context(_ database: RecallDatabase, _ folder: URL) -> CaptureContext {
        CaptureContext(
            config: RecallConfig(dataDirectory: folder),
            hardware: PerfEngine.size < 384 ? .light : .heavy,
            database: database,
            mediaFiles: LazyMediaFiles(dataDirectory: folder, keyStore: PerfKeys())
        )
    }

    static func panel(_ database: RecallDatabase, _ folder: URL) -> PanelSearch {
        PanelSearch(
            context: context(database, folder),
            search: ServiceSearch(database: database, engine: PerfEngine())
        )
    }
}

struct Ops {
    typealias Body = () async throws -> String

    nonisolated(unsafe) static var background: Task<Void, Never>?

    let folder: URL
    let database: RecallDatabase
    let panel: PanelSearch
    let context: CaptureContext
    let now: Date
    let openMilliseconds: Double

    init(_ folder: URL) throws {
        self.folder = folder
        let start = ContinuousClock.now
        database = try Perf.open(folder)
        openMilliseconds = (ContinuousClock.now - start) / .milliseconds(1)
        panel = Perf.panel(database, folder)
        context = Perf.context(database, folder)
        now = try PerfHistory.newest(database)
    }

    static let common = PerfText.words[0]
    static let medium = PerfText.words[900]
    static let rare = PerfText.words[30_000]

    func request(_ query: String, _ mode: SearchMode, days: Double? = nil)
        -> RecallKit.SearchRequest
    {
        RecallKit.SearchRequest(
            query: query,
            mode: mode,
            since: days.map { now.addingTimeInterval(-$0 * 86_400) },
            limit: 40
        )
    }

    static func digest(_ items: [SearchItem]) -> String {
        let text = items.map { item in
            let id =
                switch item.source {
                case .screen(let moment): moment.id.uuidString
                case .audio(let record): "\(record.id ?? -1)"
                }
            return "\(id)|\(item.snippet)|\(item.similar)|\(item.foundBy.map(\.rawValue).sorted())"
        }.joined(separator: "\n")
        let hash = SHA256.hash(data: Data(text.utf8)).prefix(4)
        return "\(items.count):" + hash.map { String(format: "%02x", $0) }.joined()
    }

    func search(_ query: String, _ mode: SearchMode, days: Double? = nil) -> Body {
        let input = request(query, mode, days: days)
        return { Self.digest(try await panel.page(input).items) }
    }

    func item(_ share: Double) throws -> SearchItem {
        let statement = try database.database.prepare("SELECT max(rowid) FROM moments")
        guard try statement.step() else { fatalError("empty") }
        let row = max(1, Int64(Double(statement.int64(at: 0) - 500) * share))
        guard let moment = try database.moments.moments(rowIDs: [row])[row] else {
            fatalError("no row")
        }
        return SearchItem(source: .screen(moment), snippet: "", score: 0, foundBy: [])
    }

    func list() throws -> [(String, Body)] {
        let newest = try item(1)
        let middle = try item(0.5)
        let oldest = try item(0)
        var list: [(String, Body)] = []
        func add(_ name: String, _ body: @escaping Body) { list.append((name, body)) }
        add("open panel: latest moments") {
            Self.digest(try await panel.page(request("", .hybrid)).items)
        }
        add("open panel: app and speaker filters") {
            let found = try await panel.filters()
            return "\(found.apps.count)+\(found.speakers.count)"
        }
        for (name, query) in [("latest moments", ""), ("rare word, keyword", Self.rare)] {
            add("while lists load: \(name)") {
                let search = panel
                Self.background = Task { _ = try? await search.filters() }
                try await Task.sleep(for: .milliseconds(3))
                return Self.digest(
                    try await panel.page(request(query, query.isEmpty ? .hybrid : .keyword)).items
                )
            }
        }
        add("open panel: latest mark, each second") {
            _ = try await panel.latestMark(request("", .hybrid))
            return ""
        }
        let queries: [(String, String)] = [
            ("2 letters", String(Self.common.prefix(2))),
            ("3 letters of a longer word", String(Self.medium.prefix(3))),
            ("common word", Self.common),
            ("medium word", Self.medium),
            ("rare word", Self.rare),
            ("three words", "\(PerfText.words[5]) \(PerfText.words[80]) \(PerfText.words[300])"),
            ("no match", "zzqxnothing"),
        ]
        for (name, query) in queries { add("type \(name), keyword", search(query, .keyword)) }
        for (name, query) in queries { add("type \(name), hybrid", search(query, .hybrid)) }
        add("type common word, hybrid, last day", search(Self.common, .hybrid, days: 1))
        add("type common word, hybrid, last week", search(Self.common, .hybrid, days: 7))
        add("meaning only", search(Self.medium, .meaning))
        let start = String(Self.common.prefix(2)) + "*"
        add("screen store, 2 letters*") {
            "\(try database.moments.search(start, limit: 120).count)"
        }
        add("speech store, 2 letters*") {
            "\(try database.transcripts.search(start, limit: 120).count)"
        }
        add("screen vectors, all") {
            var count = 0
            try database.embeddings.forEachMomentVector(
                model: PerfEngine.model,
                filter: VectorFilter()
            ) { _ in count += 1 }
            return "\(count)"
        }
        add("speech vectors, all") {
            var count = 0
            try database.embeddings.forEachTranscriptVector(
                model: PerfEngine.model,
                filter: VectorFilter()
            ) { _ in count += 1 }
            return "\(count)"
        }
        for (name, item) in [("newest", newest), ("middle", middle), ("oldest", oldest)] {
            add("open result, \(name)") {
                let found = try await MomentDetailSnapshot.load(item: item, context: context)
                return "\(found.moments.count)+\(found.transcripts.count)+\(found.frames.count)"
            }
            add("Timeline from result, \(name)") {
                let found = try await TimelineEvidence.load(items: [item], context: context)
                return "\(found.lines.count)+\(found.frames.joined().count)"
            }
        }
        for (name, seconds) in [("30 seconds", 30.0), ("1 hour", 3_600.0)] {
            let window = RecentReplayWindow(start: now.addingTimeInterval(-seconds), end: now)
            add("Replay last \(name)") {
                let items = try await RecentReplayWindow.items(in: window, context: context)
                let found = try await TimelineEvidence.load(
                    items: items,
                    context: context,
                    window: window
                )
                return "\(items.count)+\(found.frames.joined().count)"
            }
        }
        let names = PerfHistory.apps
        add("app lines: read") {
            var count = 0
            for name in names {
                count += try database.moments.recentMoments(
                    from: .distantPast, to: .distantFuture, app: name, limit: 200
                ).count
            }
            return "\(count)"
        }
        add("app lines: read and detect") {
            let shown = try names.compactMap {
                try database.moments.recentMoments(
                    from: .distantPast, to: .distantFuture, app: $0, limit: 1
                ).first
            }
            let found = try EmbeddingIndexer.chromeByApp(for: shown, moments: database.moments)
            return "\(found.count) \(found.values.map(\.count).reduce(0, +))"
        }
        add("moments, last 10 minutes") {
            "\(try database.moments.moments(from: now.addingTimeInterval(-600), to: now).count)"
        }
        add("window visits, last hour") {
            let from = now.addingTimeInterval(-3_600)
            return "\(try database.moments.windowVisits(from: from, to: now, limit: 50).count)"
        }
        add("today line, each minute") {
            try TodaySummary.read(from: database.moments, now: now).line
        }
        add("indexer: watermark after a delete") {
            let mark = try database.embeddings.watermark(model: PerfEngine.model, from: nil)
            return "\(mark.momentRowID)"
        }
        add("indexer: counts") {
            "\(try database.embeddings.counts(model: PerfEngine.model).indexedMoments)"
        }
        add("cleanup: database bytes") { "\(try database.databaseBytes().text)" }
        add("launch: pending backup check") { "\(try database.hasPendingBackupRemoval())" }
        add("save one moment") {
            var random = PerfRandom(state: UInt64.random(in: 0...UInt64.max))
            let text = (0..<4).map { _ in PerfText.block(&random) }.joined()
            try database.moments.insert(
                Moment(
                    timestamp: Date(),
                    appName: "Live",
                    bundleID: "live",
                    windowTitle: "live",
                    text: text,
                    source: .accessibility
                )
            )
            return ""
        }
        return list
    }

    static func ms(_ body: Body) async throws -> (Double, String) {
        let start = ContinuousClock.now
        let note = try await body()
        let took = (ContinuousClock.now - start) / .milliseconds(1)
        await background?.value
        background = nil
        return (took, note)
    }

    var only: [String] {
        ProcessInfo.processInfo.environment["PERF_ONLY"]?.split(separator: ";").map(String.init)
            ?? []
    }

    func all() async throws {
        print(String(format: "OP\topen database\t%.1f", openMilliseconds))
        for (name, body) in try list()
        where only.isEmpty || only.contains(where: { name.contains($0) }) {
            do {
                let (first, note) = try await Self.ms(body)
                let repeats = first > 4_000 ? 2 : first > 1_000 ? 3 : name.hasPrefix("save") ? 200 : 7
                var later: [Double] = []
                for _ in 0..<repeats { later.append(try await Self.ms(body).0) }
                later.sort()
                print(
                    String(
                        format: "OP\t%@\t%.1f\t%.1f\t%.1f\t%.1f\t%@",
                        name as NSString,
                        first,
                        later[later.count / 2],
                        later[0],
                        later[later.count - 1],
                        note as NSString
                    )
                )
            } catch { print("OP\t\(name)\tFAILED \(error)") }
        }
    }

    func memory() async throws {
        for (name, body) in try list()
        where only.isEmpty || only.contains(where: { name.contains($0) }) {
            let before = PerfMemory.now()
            sqlite3_memory_highwater(1)
            let base = Double(sqlite3_memory_used()) / 1_048_576
            let peak = PerfPeak()
            _ = try await body()
            let highest = peak.stop()
            let sqlite = Double(sqlite3_memory_highwater(0)) / 1_048_576
            print(
                String(
                    format: "MEMORY\t%@\tprocess %.0f to %.0f MB, after %.0f\tSQLite %.0f to %.0f MB",
                    name as NSString,
                    before,
                    highest,
                    PerfMemory.now(),
                    base,
                    sqlite
                )
            )
            let start = ContinuousClock.now
            let freed = malloc_zone_pressure_relief(nil, 0)
            let took = (ContinuousClock.now - start) / .milliseconds(1)
            print(
                String(
                    format: "RELIEF\t%@\tgave back %.0f MB in %.1f ms, now %.0f",
                    name as NSString,
                    Double(freed) / 1_048_576,
                    took,
                    PerfMemory.now()
                )
            )
        }
    }

    func plans() async throws {
        for (name, body) in try list()
        where only.isEmpty || only.contains(where: { name.contains($0) }) {
            _ = PerfTrace.shared.take()
            PerfTrace.shared.start(database)
            _ = try await body()
            PerfTrace.shared.stop(database)
            let top = PerfTrace.shared.take().filter { $0.ms >= 5 }.prefix(3)
            guard !top.isEmpty else { continue }
            print("PLAN\t\(name)")
            for entry in top { Self.show(entry, database) }
        }
    }

    static func show(
        _ entry: (sql: String, calls: Int, ms: Double, worst: Double),
        _ database: RecallDatabase
    ) {
        let line = entry.sql.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        print(
            String(
                format: "  SQL\t%.0f ms\tcalls %d\tworst %.0f\t%@",
                entry.ms,
                entry.calls,
                entry.worst,
                String(line.prefix(170)) as NSString
            )
        )
        guard line.hasPrefix("SELECT") || line.hasPrefix("WITH") || line.hasPrefix("DELETE"),
            let plan = try? database.database.prepare("EXPLAIN QUERY PLAN " + entry.sql)
        else { return }
        while (try? plan.step()) == true { print("    \(plan.string(at: 3) ?? "")") }
    }

    func underLoad(_ name: String, _ body: @escaping Body) async throws {
        let probe = PerfProbe()
        let other = try Perf.open(folder)
        Clean.saves(probe, app: database, other: other)
        try await Task.sleep(for: .milliseconds(400))
        let (took, note) = try await Self.ms(body)
        try await Task.sleep(for: .milliseconds(200))
        print(String(format: "BLOCKED\t%@\t%.0f\t%@", name as NSString, took, note as NSString))
        for line in probe.finish() { print(line) }
    }

    func blocked() async throws {
        let list = try list()
        try await underLoad("nothing else running") {
            try await Task.sleep(for: .seconds(5))
            return ""
        }
        for name in [
            "type 2 letters, keyword", "type common word, hybrid", "type rare word, hybrid",
            "open panel: app and speaker filters", "open result, newest", "Replay last 1 hour",
            "cleanup: database bytes", "indexer: counts",
        ] where only.isEmpty || only.contains(where: { name.contains($0) }) {
            guard let body = list.first(where: { $0.0 == name })?.1 else { continue }
            _ = try await body()
            try await underLoad(name + ", 15 in a row") {
                for _ in 0..<15 { _ = try await body() }
                return ""
            }
        }
    }

    func typing() async throws {
        let word = Self.medium
        for mode in [SearchMode.keyword, .hybrid] {
            for gap in [150, 250] {
                var waits: [Double] = []
                for _ in 0..<5 {
                    var running: [Task<Void, Never>] = []
                    for length in 2..<word.count {
                        let input = request(String(word.prefix(length)), mode)
                        let search = panel
                        running.append(Task { _ = try? await search.page(input) })
                        try await Task.sleep(for: .milliseconds(gap))
                        running.last?.cancel()
                    }
                    waits.append(try await Self.ms(search(word, mode)).0)
                    for task in running { await task.value }
                }
                waits.sort()
                let alone = try await Self.ms(search(word, mode)).0
                print(
                    String(
                        format: "TYPING\t%@\tevery %d ms\tlast key %.0f (%.0f-%.0f)\talone %.0f",
                        mode.rawValue as NSString,
                        gap,
                        waits[2],
                        waits[0],
                        waits[4],
                        alone
                    )
                )
            }
        }
    }

    func sample(_ name: String, into file: String) async throws {
        guard let body = try list().first(where: { $0.0 == name })?.1 else { return }
        let sampler = Process()
        sampler.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        sampler.arguments = ["\(getpid())", "5", "-mayDie", "-file", file]
        sampler.standardOutput = FileHandle.nullDevice
        try sampler.run()
        while sampler.isRunning { _ = try await body() }
    }
}
