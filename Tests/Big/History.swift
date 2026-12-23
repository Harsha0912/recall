import Foundation
import RecallCore

@testable import RecallStorage

struct PerfKeys: KeyStore, Sendable {
    func readKey(named name: KeyName) throws -> Data? {
        Data((0..<32).map { UInt8(truncatingIfNeeded: $0 &+ name.rawValue.count) })
    }
    func addKey(_ key: Data, named name: KeyName) throws -> Bool { false }
}

enum PerfEngine {
    static let small = ProcessInfo.processInfo.environment["BIG_MODEL"] == "small"
    static let model = small ? "minishlab/potion-base-8M@bf8b0566" : "BAAI/bge-small-en-v1.5@5c38ec7c"
    static let size = small ? 256 : 384
}

struct PerfRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

enum PerfText {
    static let syllables = [
        "ka", "lo", "mi", "ra", "ten", "vo", "shi", "bra", "qu", "del", "por", "sun", "ex", "ti",
        "gan", "wu",
    ]
    static let words: [String] = (0..<40_000).map { index in
        var rest = index
        var word = ""
        repeat {
            word += syllables[rest % 16]
            rest /= 16
        } while rest > 0
        return word + (index % 3 == 0 ? "s" : "")
    }

    static let blocks =
        ProcessInfo.processInfo.environment["PERF_BLOCKS"].flatMap(Int.init) ?? 12

    static func word(_ random: inout PerfRandom) -> String {
        if Int.random(in: 0..<20, using: &random) == 0 {
            return "n\(Int.random(in: 0..<50_000_000, using: &random))"
        }
        let place = pow(Double(words.count), Double.random(in: 0..<1, using: &random))
        return words[Int(place) - 1]
    }

    static func line(_ random: inout PerfRandom) -> String {
        let count = Int.random(in: 5...14, using: &random)
        return (0..<count).map { _ in word(&random) }.joined(separator: " ") + "\n"
    }

    static func block(_ random: inout PerfRandom) -> String {
        (0..<6).map { _ in line(&random) }.joined()
    }

    static func vector(seed: UInt64) -> [Float] {
        var random = PerfRandom(state: seed)
        let raw = (0..<PerfEngine.size).map { _ in Float.random(in: -1...1, using: &random) }
        let length = raw.reduce(Float(0)) { $0 + $1 * $1 }.squareRoot()
        return raw.map { $0 / length }
    }
}

enum PerfHistory {
    static let apps = [
        "Safari", "Notes", "Mail", "Xcode", "Slack", "Terminal", "Preview", "Figma", "Calendar",
        "Messages",
    ]

    static func generate(in folder: URL, days: Int, perDay: Int, live: Int) throws {
        let database = try RecallDatabase.open(in: folder, keyStore: PerfKeys())
        let raw = database.database
        try raw.execute("PRAGMA cache_size = -1500000")
        var random = PerfRandom(state: 7)
        var pool = (0..<400).map { _ in PerfText.block(&random) }
        let vectors = (0..<2_048).map { VectorBlob.encode(PerfText.vector(seed: UInt64($0 + 1))) }
        let now = Date()
        let clock = ContinuousClock.now
        let gap = 36_000.0 / Double(perDay)
        var recent: [Int64] = []
        let vector = try raw.prepare(
            "INSERT INTO embedding_vectors (chunk_key, vector) VALUES (randomblob(16), ?)"
        )
        let link = try raw.prepare(
            """
            INSERT INTO moment_embeddings (moment_rowid, model, chunk, vector, vector_id)
            VALUES (?, ?, ?, zeroblob(0), ?)
            """
        )
        let speech = try raw.prepare(
            """
            INSERT INTO transcript_embeddings (transcript_id, model, chunk, vector)
            VALUES (?, ?, 0, ?)
            """
        )
        func add(_ index: Int, day: Int) throws {
            let end = now.addingTimeInterval(-Double(days - 1 - day) * 86_400)
            let at = end.addingTimeInterval(-Double(perDay - index) * gap)
            let app = apps[Int.random(in: 0..<apps.count, using: &random)]
            var text = ""
            for _ in 0..<PerfText.blocks { text += pool[Int.random(in: 0..<pool.count, using: &random)] }
            for _ in 0..<3 { text += PerfText.line(&random) }
            if ProcessInfo.processInfo.environment["PERF_ERRORS"] == "1", index % 40 < 3 {
                text += "TypeError: \(PerfText.words[(day * 7 + index / 40) % 500]) is undefined\n"
            }
            var url: String?
            if app == "Safari" {
                url = "https://example.test/\(PerfText.word(&random))/\(PerfText.word(&random))"
            }
            let moment = Moment(
                timestamp: at,
                appName: app,
                bundleID: "test.\(app)",
                windowTitle: PerfText.word(&random) + " " + PerfText.word(&random),
                url: url,
                text: text,
                source: .accessibility,
                updatedAt: at.addingTimeInterval(gap * 0.8)
            )
            try database.moments.insert(moment)
            guard let row = try database.moments.rowID(for: moment.id) else { return }
            try vector.reset()
            try vector.bind(vectors[Int.random(in: 0..<vectors.count, using: &random)], at: 1)
            _ = try vector.step()
            let fresh = raw.lastInsertRowID
            recent.append(fresh)
            if recent.count > 400 { recent.removeFirst() }
            let shared = recent[Int.random(in: 0..<recent.count, using: &random)]
            var ids = [shared, fresh]
            if true {
                while ids.count < text.utf8.count / 1_200 + 1 {
                    if ids.count % 2 == 0 {
                        ids.append(recent[Int.random(in: 0..<recent.count, using: &random)])
                    } else {
                        try vector.reset()
                        try vector.bind(
                            vectors[Int.random(in: 0..<vectors.count, using: &random)],
                            at: 1
                        )
                        _ = try vector.step()
                        ids.append(raw.lastInsertRowID)
                    }
                }
            }
            for (chunk, id) in ids.enumerated() {
                try link.reset()
                try link.bind(row, at: 1)
                try link.bind(PerfEngine.model, at: 2)
                try link.bind(chunk, at: 3)
                try link.bind(id, at: 4)
                _ = try link.step()
            }
            if index % 2 == 0 {
                let saved = try database.transcripts.insert(
                    TranscriptRecord(
                        stream: index % 4 == 0 ? .mic : .system,
                        startedAt: at,
                        endedAt: at.addingTimeInterval(8),
                        speaker: "Speaker \(index % 5)",
                        text: PerfText.line(&random)
                    )
                )
                try speech.reset()
                try speech.bind(saved.id, at: 1)
                try speech.bind(PerfEngine.model, at: 2)
                try speech.bind(vectors[Int.random(in: 0..<vectors.count, using: &random)], at: 3)
                _ = try speech.step()
            }
        }
        for day in 0..<days {
            for _ in 0..<40 {
                pool[Int.random(in: 0..<pool.count, using: &random)] = PerfText.block(&random)
            }
            let single = day == days - 1 ? min(live, perDay) : 0
            try database.inTransaction {
                for index in 0..<(perDay - single) { try add(index, day: day) }
            }
            for index in (perDay - single)..<perDay { try add(index, day: day) }
            if day % 30 == 29 { print("day \(day + 1) \(ContinuousClock.now - clock)") }
        }
        try raw.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        print(
            "GENERATED days \(days) moments \(try database.moments.count()) speech",
            "\(try database.transcripts.count()) MB \(size(folder)) in \(ContinuousClock.now - clock)"
        )
    }

    static func size(_ folder: URL) -> String {
        ["", "-wal"].map { suffix in
            let path = folder.appendingPathComponent(RecallDatabase.fileName).path + suffix
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            let bytes = (attributes?[.size] as? NSNumber)?.doubleValue ?? 0
            return String(format: "%.1f", bytes / 1_000_000)
        }.joined(separator: "+")
    }

    static func newest(_ database: RecallDatabase) throws -> Date {
        let statement = try database.database.prepare(
            "SELECT max(coalesce(updated_at, timestamp)) FROM moments WHERE app_name != 'Live'"
        )
        guard try statement.step() else { return Date() }
        return statement.date(at: 0)
    }
}
