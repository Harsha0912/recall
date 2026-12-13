import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallScreen
import RecallTestSupport
import Testing

@testable import RecallStorage

private let benchOutput = ProcessInfo.processInfo.environment["RECALL_STORAGE_BENCH"]

@Test(.enabled(if: benchOutput != nil))
func simulatedHourOfScreenText() async throws {
    var report: [String: Any] = [:]
    var scenarios: [[String: Any]] = []
    for scenario in BenchScenario.allCases {
        scenarios.append(try await measure(scenario.snapshots(), name: scenario.rawValue))
    }
    let hour = BenchScenario.allCases.flatMap { $0.snapshots() }
    scenarios.append(try await measure(hour, name: "hour"))
    report["scenarios"] = scenarios
    let data = try JSONSerialization.data(
        withJSONObject: report,
        options: [.sortedKeys, .prettyPrinted]
    )
    try data.write(to: URL(fileURLWithPath: try #require(benchOutput)))
}

private func measure(_ snapshots: [ScreenSnapshot], name: String) async throws -> [String: Any] {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-storage-bench-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let pipeline = CapturePipeline(
        provider: ReplayProvider(snapshots),
        store: database.moments,
        exclusions: .defaults
    )
    var saved = 0
    var updated = 0
    let clock = ContinuousClock()
    let started = clock.now
    for _ in snapshots {
        switch try pipeline.captureOnce() {
        case .saved: saved += 1
        case .updated: updated += 1
        default: break
        }
    }
    let writeSeconds = (clock.now - started) / .seconds(1)
    let engine = CountingEngine()
    let indexer = EmbeddingIndexer(
        database: database,
        engine: engine,
        battery: BatteryCheck { false }
    )
    try await indexer.indexAll(now: { .distantFuture })
    _ = try database.purgeDeletedContent()
    var result: [String: Any] = [
        "name": name,
        "snapshots": snapshots.count,
        "momentsSaved": saved,
        "momentsUpdated": updated,
        "writeSeconds": writeSeconds,
        "chunksEmbedded": engine.counter.value,
        "databaseBytes": try usedBytes(database),
        "plainTextBytes": snapshots.reduce(0) { $0 + $1.text.utf8.count },
    ]
    result["tables"] = try tableBytes(database)
    result["queries"] = try queryResults(database)
    return result
}

private func usedBytes(_ database: RecallDatabase) throws -> Int {
    try database.database.locked {
        let pages = try database.database.prepare("PRAGMA page_count")
        _ = try pages.step()
        let free = try database.database.prepare("PRAGMA freelist_count")
        _ = try free.step()
        let size = try database.database.prepare("PRAGMA page_size")
        _ = try size.step()
        return (pages.int(at: 0) - free.int(at: 0)) * size.int(at: 0)
    }
}

private func tableBytes(_ database: RecallDatabase) throws -> [String: Int] {
    try database.database.locked {
        let statement = try database.database.prepare(
            "SELECT name, sum(pgsize) FROM dbstat GROUP BY name"
        )
        var sizes: [String: Int] = [:]
        while try statement.step() {
            sizes[statement.string(at: 0) ?? "?"] = statement.int(at: 1)
        }
        return sizes
    }
}

private let benchQueries = [
    "quarterly", "lunar", "invoice", "meeting", "vendo", "tralo*", "sync notes", "draft",
    "budget review", "kalimbo", "10", "morning", "Safari", "Notes", "Messages", "pelorin",
]

private func queryResults(_ database: RecallDatabase) throws -> [String: [String]] {
    var results: [String: [String]] = [:]
    for query in benchQueries {
        results[query] = try database.moments.search(query, limit: 100_000).map {
            "\($0.moment.timestamp.timeIntervalSince1970)|\($0.moment.appName)|\($0.snippet.count)"
        }
    }
    return results
}

private final class ReplayProvider: ScreenSnapshotProvider {
    private var snapshots: [ScreenSnapshot]
    private var index = 0

    init(_ snapshots: [ScreenSnapshot]) {
        self.snapshots = snapshots
    }

    func snapshot() throws -> ScreenSnapshot? {
        guard index < snapshots.count else { return nil }
        defer { index += 1 }
        return snapshots[index]
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    func add(_ amount: Int) {
        lock.withLock { count += amount }
    }
}

private struct CountingEngine: EmbeddingEngine {
    let counter = Counter()
    let inner = HashingEmbeddingEngine(modelID: "bench-384", dimensions: 384, maxCharacters: 1_200)

    var modelID: String { inner.modelID }
    var dimensions: Int { inner.dimensions }
    var maxCharacters: Int { inner.maxCharacters }

    func prepare() async throws {}

    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        counter.add(texts.count)
        return try await inner.embed(texts, as: purpose)
    }
}

private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

private enum BenchScenario: String, CaseIterable {
    case document
    case scrolling
    case chat

    static let start = 1_800_000_000.0
    static let captureInterval = 2.0
    static let captures = 600

    func snapshots() -> [ScreenSnapshot] {
        var random = SeededRandom(state: UInt64(rawValue.utf8.reduce(7) { $0 &* 31 &+ UInt64($1) }))
        let offset = Double(BenchScenario.allCases.firstIndex(of: self) ?? 0) * 1_200
        switch self {
        case .document: return Self.document(&random, startingAt: Self.start + offset)
        case .scrolling: return Self.scrolling(&random, startingAt: Self.start + offset)
        case .chat: return Self.chat(&random, startingAt: Self.start + offset)
        }
    }

    static let syllables = [
        "ka", "lo", "mi", "ren", "tra", "vel", "do", "sun", "pe", "lor", "in", "ba", "qua",
        "ter", "ly", "mon", "ri", "ga", "zo", "fen", "ul", "che", "dra", "nis", "ou", "pra",
    ]

    static let common = [
        "the", "and", "a", "to", "of", "in", "for", "with", "on", "is", "that", "we", "it",
        "quarterly", "budget", "review", "meeting", "invoice", "draft", "notes", "morning",
        "sync", "lunar", "project", "team", "plan", "week", "update", "launch", "report",
    ]

    static func word(_ random: inout SeededRandom) -> String {
        if Int.random(in: 0..<10, using: &random) < 6 {
            return common.randomElement(using: &random) ?? "the"
        }
        let count = Int.random(in: 1...3, using: &random)
        return (0..<count).map { _ in syllables.randomElement(using: &random) ?? "ka" }.joined()
    }

    static func sentence(_ random: inout SeededRandom, words: ClosedRange<Int> = 8...20) -> String {
        let count = Int.random(in: words, using: &random)
        let text = (0..<count).map { _ in word(&random) }.joined(separator: " ")
        return text.prefix(1).uppercased() + text.dropFirst() + "."
    }

    static func paragraph(_ random: inout SeededRandom) -> String {
        (0..<Int.random(in: 2...5, using: &random)).map { _ in sentence(&random) }
            .joined(separator: " ")
    }

    static func clock(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60) % (24 * 60)
        return String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    static func document(
        _ random: inout SeededRandom,
        startingAt start: Double
    ) -> [ScreenSnapshot] {
        var paragraphs = (0..<24).map { _ in paragraph(&random) }
        var snapshots: [ScreenSnapshot] = []
        for step in 0..<captures {
            let now = start + Double(step) * captureInterval
            let roll = Int.random(in: 0..<100, using: &random)
            if roll < 45 {
                let index = Int.random(in: 0..<paragraphs.count, using: &random)
                var words = paragraphs[index].split(separator: " ").map(String.init)
                words.insert(word(&random), at: Int.random(in: 0..<words.count, using: &random))
                paragraphs[index] = words.joined(separator: " ")
            } else if roll < 50 {
                paragraphs.append(paragraph(&random))
            }
            let words = paragraphs.reduce(0) { $0 + $1.split(separator: " ").count }
            let chrome = [
                "File Edit Format View Window Help",
                "Quarterly plan draft",
                "Body  Helvetica  12  B I U",
            ]
            let footer = ["\(words) words", "Edited \(clock(now))"]
            snapshots.append(
                ScreenSnapshot(
                    appName: "TextEdit",
                    bundleID: "com.apple.TextEdit",
                    windowTitle: "Quarterly plan draft.rtf",
                    text: (chrome + paragraphs + footer).joined(separator: "\n"),
                    capturedAt: Date(timeIntervalSince1970: now)
                )
            )
        }
        return snapshots
    }

    static func scrolling(
        _ random: inout SeededRandom,
        startingAt start: Double
    ) -> [ScreenSnapshot] {
        var snapshots: [ScreenSnapshot] = []
        var page = 0
        var lines: [String] = []
        var top = 0
        let viewport = 45
        for step in 0..<captures {
            let now = start + Double(step) * captureInterval
            if step % 150 == 0 {
                page += 1
                lines = (0..<400).map { _ in sentence(&random, words: 6...14) }
                top = 0
            } else if Int.random(in: 0..<100, using: &random) < 60 {
                top = min(top + Int.random(in: 2...10, using: &random), lines.count - viewport)
            }
            let chrome = [
                "Back Forward Reload", "Lunar launch notes - Wiki", "Project sync notes",
                "Invoice tracker", "Bookmarks: Mail Calendar Docs Wiki News",
            ]
            snapshots.append(
                ScreenSnapshot(
                    appName: "Safari",
                    bundleID: "com.apple.Safari",
                    windowTitle: "Article \(page) - Wiki",
                    url: "https://wiki.example.test/article/\(page)",
                    text: (chrome + lines[top..<(top + viewport)]).joined(separator: "\n"),
                    capturedAt: Date(timeIntervalSince1970: now)
                )
            )
        }
        return snapshots
    }

    static func chat(
        _ random: inout SeededRandom,
        startingAt start: Double
    ) -> [ScreenSnapshot] {
        let names = (0..<15).map { _ in
            word(&random).capitalized + " " + word(&random).capitalized
        }
        var lastMessage = names.map { _ in Self.sentence(&random, words: 4...9) }
        var lastAt = names.map { _ in start - Double.random(in: 60...7_200, using: &random) }
        var messages = (0..<25).map { _ in Self.sentence(&random, words: 3...16) }
        var snapshots: [ScreenSnapshot] = []
        for step in 0..<captures {
            let now = start + Double(step) * captureInterval
            if Int.random(in: 0..<100, using: &random) < 7 {
                let message = Self.sentence(&random, words: 3...16)
                messages.removeFirst()
                messages.append(message)
                lastMessage[0] = message
                lastAt[0] = now
            }
            if Int.random(in: 0..<100, using: &random) < 2 {
                let other = Int.random(in: 1..<names.count, using: &random)
                lastMessage[other] = Self.sentence(&random, words: 4...9)
                lastAt[other] = now
            }
            let sidebar = names.indices.flatMap { index -> [String] in
                let minutes = Int((now - lastAt[index]) / 60)
                let age = minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h"
                return [names[index], lastMessage[index], age]
            }
            let header = [names[0], "Active now", clock(now)]
            snapshots.append(
                ScreenSnapshot(
                    appName: "Messages",
                    bundleID: "com.apple.MobileSMS",
                    windowTitle: "Messages",
                    text: (header + sidebar + messages + ["iMessage"]).joined(separator: "\n"),
                    capturedAt: Date(timeIntervalSince1970: now)
                )
            )
        }
        return snapshots
    }
}
