import Foundation
import Testing

@testable import RecallStorage

private let benchOutput = ProcessInfo.processInfo.environment["RECALL_UPGRADE_BENCH"]
private let benchMoments = Int(ProcessInfo.processInfo.environment["RECALL_UPGRADE_MOMENTS"] ?? "")

@Test(.enabled(if: benchOutput != nil))
func upgradingAHundredThousandMomentsIsTimedWithItsBackup() throws {
    let count = benchMoments ?? 100_000
    let folder = try makeTemporaryFolder("upgrade-bench")
    defer { try? FileManager.default.removeItem(at: folder) }
    let key = DatabaseKey.random()
    let url = folder.appendingPathComponent(RecallDatabase.fileName)
    let clock = ContinuousClock()
    let built = clock.now
    var plainBytes = 0
    do {
        let connection = try Database(url: url, key: key)
        try connection.execute("PRAGMA journal_mode = WAL")
        try Schema.migrate(connection, steps: Array(Schema.migrations.prefix(4)))
        plainBytes = try fill(connection, moments: count)
    }
    let buildSeconds = (clock.now - built) / .seconds(1)
    let before = fileBytes(url.path) + fileBytes(url.path + "-wal")
    let started = clock.now
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore(key: key))
    let upgradeSeconds = (clock.now - started) / .seconds(1)
    let backup = DatabaseUpgrade.backupBytes(in: folder)
    let found = try database.moments.search("quarterly budget", limit: 10).count
    let report: [String: Any] = [
        "moments": count,
        "plainTextBytes": plainBytes,
        "buildSeconds": buildSeconds,
        "databaseBytesBefore": before,
        "upgradeSeconds": upgradeSeconds,
        "backupBytes": backup,
        "databaseBytesAfter": fileBytes(url.path) + fileBytes(url.path + "-wal"),
        "searchHits": found,
    ]
    let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
    try data.write(to: URL(fileURLWithPath: try #require(benchOutput)))
}

private func fill(_ connection: Database, moments count: Int) throws -> Int {
    var random = BenchRandom(state: 42)
    var plain = 0
    try connection.inTransaction {
        let moment = try connection.prepare(
            """
            INSERT INTO moments (id, timestamp, app_name, bundle_id, window_title, text, source)
            VALUES (?, ?, ?, ?, ?, ?, 'accessibility')
            """
        )
        let vector = try connection.prepare(
            "INSERT INTO moment_embeddings (moment_rowid, model, chunk, vector) VALUES (?, ?, ?, ?)"
        )
        let apps = ["Notes", "Safari", "Messages", "Mail", "Xcode", "Finder", "Slack", "Preview"]
        for index in 0..<count {
            var text = ""
            while text.utf8.count < 3_000 {
                text += BenchText.paragraph(&random) + "\n"
            }
            plain += text.utf8.count
            let app = apps[index % apps.count]
            try moment.reset()
            try moment.bind(UUID().uuidString, at: 1)
            try moment.bind(1_780_000_000.0 + Double(index) * 12, at: 2)
            try moment.bind(app, at: 3)
            try moment.bind("com.example.\(app.lowercased())", at: 4)
            try moment.bind(BenchText.sentence(&random, words: 3...7), at: 5)
            try moment.bind(text, at: 6)
            _ = try moment.step()
            let rowID = connection.lastInsertRowID
            for chunk in 0..<3 {
                let floats = (0..<384).map { _ in Float.random(in: -1...1, using: &random) }
                try vector.reset()
                try vector.bind(rowID, at: 1)
                try vector.bind("BAAI/bge-small-en-v1.5", at: 2)
                try vector.bind(chunk, at: 3)
                try vector.bind(floats.withUnsafeBytes { Data($0) }, at: 4)
                _ = try vector.step()
            }
        }
    }
    return plain
}

private func fileBytes(_ path: String) -> Int {
    let attributes = try? FileManager.default.attributesOfItem(atPath: path)
    return (attributes?[.size] as? NSNumber)?.intValue ?? 0
}

private struct BenchRandom: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state
    }
}

private enum BenchText {
    static let syllables = [
        "ka", "lo", "mi", "ren", "tra", "vel", "do", "sun", "pe", "lor", "in", "ba", "qua",
        "ter", "ly", "mon", "ri", "ga", "zo", "fen", "ul", "che", "dra", "nis", "ou", "pra",
    ]

    static let common = [
        "the", "and", "a", "to", "of", "in", "for", "with", "on", "is", "that", "we", "it",
        "quarterly", "budget", "review", "meeting", "invoice", "draft", "notes", "morning",
        "sync", "lunar", "project", "team", "plan", "week", "update", "launch", "report",
    ]

    static func word(_ random: inout BenchRandom) -> String {
        if Int.random(in: 0..<10, using: &random) < 6 {
            return common.randomElement(using: &random) ?? "the"
        }
        let count = Int.random(in: 1...3, using: &random)
        return (0..<count).map { _ in syllables.randomElement(using: &random) ?? "ka" }.joined()
    }

    static func sentence(_ random: inout BenchRandom, words: ClosedRange<Int> = 8...20) -> String {
        let count = Int.random(in: words, using: &random)
        let text = (0..<count).map { _ in word(&random) }.joined(separator: " ")
        return text.prefix(1).uppercased() + text.dropFirst() + "."
    }

    static func paragraph(_ random: inout BenchRandom) -> String {
        (0..<Int.random(in: 2...5, using: &random)).map { _ in sentence(&random) }
            .joined(separator: " ")
    }
}
