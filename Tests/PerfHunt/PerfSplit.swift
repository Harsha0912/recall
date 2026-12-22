import Foundation
import RecallCore
import RecallEmbeddings

@testable import RecallKit
@testable import RecallServer
@testable import RecallStorage

final class SplitClock: @unchecked Sendable {
    static let shared = SplitClock()
    private let lock = NSLock()
    private var total: [String: Double] = [:]

    func add(_ name: String, _ ms: Double) {
        lock.withLock { total[name, default: 0] += ms }
    }

    func take() -> [String: Double] {
        lock.withLock {
            defer { total = [:] }
            return total
        }
    }
}

struct SplitEngine: EmbeddingEngine {
    let inner: any EmbeddingEngine
    var modelID: String { inner.modelID }
    var dimensions: Int { inner.dimensions }
    var maxCharacters: Int { inner.maxCharacters }

    func prepare() async throws { try await inner.prepare() }

    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        let start = ContinuousClock.now
        try await inner.prepare()
        let ready = ContinuousClock.now
        let vectors = try await inner.embed(texts, as: purpose)
        SplitClock.shared.add("helper", (ready - start) / .milliseconds(1))
        SplitClock.shared.add("vector", (ContinuousClock.now - ready) / .milliseconds(1))
        return vectors
    }

    func stop() async { await inner.stop() }
}

struct SplitInstantEngine: EmbeddingEngine {
    let modelID = EmbeddingModel.bgeSmallEnglish.id
    let dimensions = 384
    let maxCharacters = 1_200
    func prepare() async throws {}
    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        texts.map { PerfText.vector(seed: TextBlocks.hash($0)) }
    }
}

final class SplitClient {
    let process = Process()
    let input = Pipe()
    let output = Pipe()
    var buffer = Data()
    var id = 0

    init(_ executable: URL, _ arguments: [String], _ environment: [String: String] = [:]) throws {
        process.executableURL = executable
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.standardError
        try process.run()
    }

    func line() -> Data {
        while true {
            if let end = buffer.firstIndex(of: 10) {
                let line = Data(buffer[buffer.startIndex..<end])
                buffer.removeSubrange(buffer.startIndex...end)
                return line
            }
            let chunk = output.fileHandleForReading.availableData
            guard !chunk.isEmpty else { return Data() }
            buffer.append(chunk)
        }
    }

    func ask(_ method: String, _ params: [String: Any]) throws -> Data {
        id += 1
        let body: [String: Any] = [
            "jsonrpc": "2.0", "id": id, "method": method, "params": params,
        ]
        let data = try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
        try input.fileHandleForWriting.write(contentsOf: data + Data("\n".utf8))
        return line()
    }

    func start() throws {
        let reply = try ask(
            "initialize",
            [
                "protocolVersion": "2025-11-25", "capabilities": [String: Any](),
                "clientInfo": ["name": "perf", "version": "1"],
            ]
        )
        guard !reply.isEmpty else { fatalError("no start") }
    }

    func stop() {
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
    }
}

enum Split {
    static let executable = Bundle.main.executableURL!

    static func helper(_ tier: String) async throws {
        let engine = MeaningSetup(tier: HardwareTier(rawValue: tier)!, worker: nil)
            .inProcessEngine()!
        let watch = ParentWatch(parent: getppid()) { Foundation.exit(0) }
        try await EmbeddingWorker(engine: engine).serve(FileHandle.standardInput.bytes.lines) {
            print($0)
            fflush(stdout)
        }
        withExtendedLifetime(watch) {}
    }

    static func fetch(_ folder: URL) async throws {
        try await ModelFolder(root: folder).download(.bgeSmallEnglish)
        print("MODEL ready")
    }

    static func engine() -> any EmbeddingEngine {
        guard ProcessInfo.processInfo.environment["PERF_REAL"] == "1" else {
            return SplitInstantEngine()
        }
        return WorkerEmbeddingEngine(
            model: .bgeSmallEnglish,
            launch: .recallIndexWorker(executable: executable, tier: .heavy)
        )
    }

    static func server(_ folder: URL) async throws {
        let opening = ContinuousClock.now
        let database = try Perf.open(folder)
        SplitClock.shared.add("open", (ContinuousClock.now - opening) / .milliseconds(1))
        let queries = RecallQueries(
            database: database,
            searcher: ServiceSearch(database: database, engine: SplitEngine(inner: engine())),
            control: RecordingControl(dataDirectory: folder),
            dataDirectory: folder
        )
        let server = MCPServer(queries: queries, activity: MCPActivity(dataDirectory: folder))
        PerfTrace.shared.start(database)
        while let line = readLine(strippingNewline: true) {
            _ = PerfTrace.shared.take()
            let start = ContinuousClock.now
            guard let reply = await server.handle(Data(line.utf8)) else { continue }
            let whole = (ContinuousClock.now - start) / .milliseconds(1)
            var parts = SplitClock.shared.take()
            parts["inside"] = whole
            parts["memory"] = ServeGauge.footprint()
            for entry in PerfTrace.shared.take() {
                let name =
                    if entry.sql.contains("_fts MATCH") {
                        "words"
                    } else if entry.sql.contains("_embeddings") {
                        "vectors"
                    } else if entry.sql.contains("m.app_name = ?3 COLLATE NOCASE") {
                        "app lines read"
                    } else {
                        "other reads"
                    }
                parts[name, default: 0] += entry.ms
                parts[name + " count", default: 0] += Double(entry.calls)
            }
            let stats = try JSONSerialization.data(withJSONObject: parts)
            print(String(decoding: reply, as: UTF8.self))
            print(String(decoding: stats, as: UTF8.self))
            fflush(stdout)
        }
    }

    static func plainReply(_ reply: Data) -> String {
        String(decoding: reply, as: UTF8.self).replacing(/asOf\\":\\"[^"]*"/, with: "")
    }

    static func questions() -> [String] {
        if let count = ProcessInfo.processInfo.environment["PERF_WORDS"].flatMap(Int.init) {
            return (0..<12).map { index in
                (0..<count).map { place in
                    let share = (Double(place) + 0.3 + Double(index) / 24) / Double(count)
                    return PerfText.words[Int(pow(12_000, share)) + 8]
                }.joined(separator: " ")
            }
        }
        return (0..<12).map { index in
            [40 + index * 7, 300 + index * 41, 3_000 + index * 977].prefix(1 + index % 3)
                .map { PerfText.words[$0] }.joined(separator: " ")
        }
    }

    static let shown = [
        "helper", "vector", "words", "vectors", "app lines read", "other reads", "rest", "pipe",
        "words count",
    ]

    static func call(_ client: SplitClient, _ tool: String, _ text: String) throws
        -> [String: Double]
    {
        let start = ContinuousClock.now
        var arguments = ["q": text]
        arguments["since"] = ProcessInfo.processInfo.environment["PERF_SINCE"]
        let reply = try client.ask("tools/call", ["name": tool, "arguments": arguments])
        let total = (ContinuousClock.now - start) / .milliseconds(1)
        guard !reply.isEmpty, !String(decoding: reply, as: UTF8.self).contains("\"isError\"") else {
            fatalError("bad reply \(String(decoding: reply.prefix(300), as: UTF8.self))")
        }
        var parts = try stats(client)
        let inside = parts["inside"] ?? 0
        let known = ["helper", "vector", "words", "vectors", "app lines read", "other reads"]
            .reduce(0) { $0 + (parts[$1] ?? 0) }
        parts["rest"] = inside - known
        parts["pipe"] = total - inside
        parts["total"] = total
        parts["bytes"] = Double(reply.count)
        parts["digest"] = Double(TextBlocks.hash(plainReply(reply)) & 0xFFFF_FFFF)
        return parts
    }

    static func stats(_ client: SplitClient) throws -> [String: Double] {
        try JSONSerialization.jsonObject(with: client.line()) as? [String: Double] ?? [:]
    }

    static func text(_ parts: [String: Double]) -> String {
        shown.map { "\($0) \(String(format: "%.0f", parts[$0] ?? 0))" }.joined(separator: "\t")
    }

    static func middle(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

    static func client(_ folder: URL, _ label: String) throws {
        for round in 1...3 {
            let spawn = ContinuousClock.now
            let client = try SplitClient(executable, ["splitserver", folder.path])
            try client.start()
            let started = (ContinuousClock.now - spawn) / .milliseconds(1)
            let opened = try stats(client)["open"] ?? 0
            let first = try call(client, "search", "\(questions()[round]) first")
            print(
                String(
                    format: "START\t%@\t%d\tto first reply %.0f\topen %.0f\tfirst search %.0f\t%@",
                    label as NSString, round, started, opened, first["total"] ?? 0,
                    text(first) as NSString
                )
            )
            if round == 3 {
                for (tool, repeats) in [("search", 2), ("ask", 1)] {
                    var calls: [[String: Double]] = []
                    for _ in 0..<repeats {
                        for question in questions() {
                            calls.append(try call(client, tool, question))
                        }
                    }
                    let digests = calls.map { String(format: "%.0f/%.0f", $0["digest"] ?? 0, $0["bytes"] ?? 0) }
                    print("ANSWERS\t\(tool)\t\(digests.joined(separator: " "))")
                    var parts: [String: Double] = [:]
                    for name in shown { parts[name] = middle(calls.map { $0[name] ?? 0 }) }
                    let totals = calls.map { $0["total"] ?? 0 }
                    print(
                        String(
                            format: "CALL\t%@\t%@\tmiddle %.0f\tslowest %.0f\t%@",
                            label as NSString, tool as NSString, middle(totals),
                            totals.max() ?? 0, text(parts) as NSString
                        )
                    )
                }
            }
            client.stop()
        }
    }

    static func first(_ folder: URL, _ label: String, _ tool: String) throws {
        let client = try SplitClient(executable, ["splitserver", folder.path])
        try client.start()
        let opened = try stats(client)["open"] ?? 0
        let calls = try questions()[1...4].map { try call(client, tool, $0) }
        for (index, parts) in calls.enumerated() {
            print(
                String(
                    format: "FIRST\t%@\t%@\t%d\ttotal %.0f\topen %.0f\tmemory %.0f\t%@\t%.0f",
                    label as NSString, tool as NSString, index, parts["total"] ?? 0, opened,
                    parts["memory"] ?? 0, text(parts) as NSString, parts["digest"] ?? 0
                )
            )
        }
        client.stop()
    }

    static func profile(_ folder: URL, _ tool: String, _ file: String) throws {
        let client = try SplitClient(executable, ["splitserver", folder.path])
        try client.start()
        _ = try stats(client)
        for question in questions().prefix(3) { _ = try call(client, tool, question) }
        let sampler = Process()
        sampler.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        sampler.arguments = [
            "\(client.process.processIdentifier)", "12", "-mayDie", "-file", file,
        ]
        sampler.standardOutput = FileHandle.nullDevice
        try sampler.run()
        var count = 0
        while sampler.isRunning {
            _ = try call(client, tool, questions()[count % 12])
            count += 1
        }
        print("PROFILE\t\(tool)\tcalls \(count)")
        client.stop()
    }

    static func launch(_ recall: String, _ empty: String) throws {
        for round in 1...5 {
            let start = ContinuousClock.now
            let client = try SplitClient(
                URL(fileURLWithPath: recall), ["mcp"], ["RECALL_DATA_DIR": empty]
            )
            try client.start()
            let ms = (ContinuousClock.now - start) / .milliseconds(1)
            print(String(format: "LAUNCH\trecall mcp, nothing recorded\t%d\t%.0f", round, ms))
            client.stop()
        }
    }

    static func layers(_ folder: URL) throws {
        let database = try Perf.open(folder)
        var shown: [Moment] = []
        var bytes = 0
        for app in PerfHistory.apps {
            let recent = try database.moments.recentMoments(
                from: .distantPast, to: .distantFuture, app: app, limit: 200
            )
            bytes += recent.reduce(0) { $0 + $1.text.utf8.count }
            if let newest = recent.first { shown.append(newest) }
        }
        var whole: [Double] = []
        for _ in 0..<5 {
            let start = ContinuousClock.now
            _ = try EmbeddingIndexer.chromeByApp(for: shown, moments: database.moments)
            whole.append((ContinuousClock.now - start) / .milliseconds(1))
        }
        print(
            String(
                format: "APPLINES\t%d apps\tKB read %d\tmiddle %.0f ms",
                shown.count, bytes / 1_024, middle(whole)
            )
        )
    }

    static func saves(_ folder: URL, _ label: String, _ seconds: Double) throws {
        let database = try Perf.open(folder)
        var random = PerfRandom(state: 77)
        let start = ContinuousClock.now
        var waits: [Double] = []
        var failed = 0
        print("SAVING")
        fflush(stdout)
        while (ContinuousClock.now - start) / .seconds(1) < seconds {
            let moment = Moment(
                timestamp: Date(),
                appName: "Notes",
                bundleID: "test.Notes",
                windowTitle: "recording",
                text: (0..<12).map { _ in PerfText.block(&random) }.joined(),
                source: .accessibility
            )
            let began = ContinuousClock.now
            do { try database.moments.insert(moment) } catch { failed += 1 }
            waits.append((ContinuousClock.now - began) / .milliseconds(1))
            usleep(20_000)
        }
        waits.sort()
        print(
            String(
                format: "SAVES\t%@\t%d\tfailed %d\tmiddle %.1f\tslow 1 in 100 %.1f\tslowest %.1f",
                label as NSString, waits.count, failed, waits[waits.count / 2],
                waits[waits.count * 99 / 100], waits.last ?? 0
            )
        )
    }

    static func recorder(_ folder: URL) async throws {
        let database = try Perf.open(folder)
        let indexer = EmbeddingIndexer(
            database: database, engine: engine(), idleSleep: .seconds(1)
        )
        try await indexer.start()
        var random = PerfRandom(state: 99)
        while getppid() > 1 {
            var moment = Moment(
                timestamp: Date().addingTimeInterval(-120),
                appName: "Notes",
                bundleID: "test.Notes",
                windowTitle: "recording",
                text: (0..<PerfText.blocks).map { _ in PerfText.block(&random) }.joined(),
                source: .accessibility
            )
            try database.moments.insert(moment)
            try await Task.sleep(for: .milliseconds(500))
            moment.text += PerfText.line(&random)
            try database.moments.update(moment)
            try await Task.sleep(for: .milliseconds(500))
        }
        await indexer.stop()
    }

    static func run(_ arguments: [String]) async throws -> Bool {
        switch arguments[1] {
        case "index": try await helper(arguments[4])
        case "splitfetch": try await fetch(URL(fileURLWithPath: arguments[2]))
        case "splitserver": try await server(URL(fileURLWithPath: arguments[2]))
        case "splitclient":
            try client(URL(fileURLWithPath: arguments[2]), arguments[3])
        case "splitlaunch": try launch(arguments[2], arguments[3])
        case "splitprofile":
            try profile(URL(fileURLWithPath: arguments[2]), arguments[3], arguments[4])
        case "splitsaves":
            try saves(URL(fileURLWithPath: arguments[2]), arguments[3], Double(arguments[4])!)
        case "splitfirst":
            try first(URL(fileURLWithPath: arguments[2]), arguments[3], arguments[4])
        case "splitlayers": try layers(URL(fileURLWithPath: arguments[2]))
        case "splitrecorder": try await recorder(URL(fileURLWithPath: arguments[2]))
        case "coldscan":
            try Cold.run(URL(fileURLWithPath: arguments[2]), arguments[3])
        default: return false
        }
        return true
    }
}
