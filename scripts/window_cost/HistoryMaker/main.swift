import Foundation
import RecallCore

@testable import RecallStorage

struct PerfKeys: KeyStore, Sendable {
    func readKey(named name: KeyName) throws -> Data? {
        Data((0..<32).map { UInt8(truncatingIfNeeded: $0 &+ name.rawValue.count) })
    }
    func addKey(_ key: Data, named name: KeyName) throws -> Bool { false }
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
        let raw = (0..<256).map { _ in Float.random(in: -1...1, using: &random) }
        let length = raw.reduce(Float(0)) { $0 + $1 * $1 }.squareRoot()
        return raw.map { $0 / length }
    }
}

enum PerfHistory {
    static let model = "minishlab/potion-base-8M@bf8b0566"
    static let apps = [
        "Safari", "Notes", "Mail", "Xcode", "Slack", "Terminal", "Preview", "Figma", "Calendar",
        "Messages",
    ]

    static func generate(in folder: URL, days: Int, perDay: Int) throws {
        let database = try RecallDatabase.open(in: folder, keyStore: PerfKeys())
        let raw = database.database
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
            for _ in 0..<3 { text += pool[Int.random(in: 0..<pool.count, using: &random)] }
            for _ in 0..<3 { text += PerfText.line(&random) }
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
            for (chunk, id) in [shared, fresh].enumerated() {
                try link.reset()
                try link.bind(row, at: 1)
                try link.bind(model, at: 2)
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
                try speech.bind(model, at: 2)
                try speech.bind(vectors[Int.random(in: 0..<vectors.count, using: &random)], at: 3)
                _ = try speech.step()
            }
        }
        for day in 0..<days {
            for _ in 0..<40 {
                pool[Int.random(in: 0..<pool.count, using: &random)] = PerfText.block(&random)
            }
            try database.inTransaction {
                for index in 0..<perDay { try add(index, day: day) }
            }
            if days - day <= 14 {
                try database.inTransaction {
                    try addVideo(database, folder, day: day, days: days, now: now)
                }
            }
            if day % 100 == 99 { print("day \(day + 1) \(ContinuousClock.now - clock)") }
        }
        try raw.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        print(
            "GENERATED days \(days) moments \(try database.moments.count()) speech",
            "\(try database.transcripts.count()) MB \(size(folder)) in \(ContinuousClock.now - clock)"
        )
    }

    private static func addVideo(
        _ database: RecallDatabase,
        _ folder: URL,
        day: Int,
        days: Int,
        now: Date
    ) throws {
        let media = folder.appendingPathComponent("media/video/x")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        let end = now.addingTimeInterval(-Double(days - 1 - day) * 86_400)
        for part in 0..<120 {
            let at = end.addingTimeInterval(-36_000 + Double(part) * 300)
            let segment = try database.video.insertSegment(
                VideoSegment(
                    displayID: 1,
                    file: "media/video/x/\(day)-\(part).mp4.enc",
                    startedAt: at,
                    endedAt: at.addingTimeInterval(300),
                    bytes: 3_000_000,
                    width: 1_920,
                    height: 1_080
                )
            )
            let file = media.appendingPathComponent("\(day)-\(part).mp4.enc")
            FileManager.default.createFile(atPath: file.path, contents: nil)
            truncate(file.path, 3_000_000)
            guard let id = segment.id else { continue }
            for frame in 0..<100 {
                let time = at.addingTimeInterval(Double(frame) * 3)
                try database.video.insertFrame(
                    FrameRecord(
                        capturedAt: time,
                        displayID: 1,
                        videoSegmentID: id,
                        offsetMilliseconds: frame * 3_000,
                        momentRowID: try database.moments.rowID(atOrBefore: time)
                    )
                )
            }
        }
    }

    static func size(_ folder: URL) -> String {
        ["", "-wal"].map { suffix in
            let path = folder.appendingPathComponent(RecallDatabase.fileName).path + suffix
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            let bytes = (attributes?[.size] as? NSNumber)?.doubleValue ?? 0
            return String(format: "%.1f", bytes / 1_000_000)
        }.joined(separator: "+")
    }
}

func timed(_ name: String, _ work: () throws -> String) rethrows {
    var before = rusage()
    getrusage(RUSAGE_SELF, &before)
    let start = ContinuousClock.now
    let answer = try work()
    let wall = ContinuousClock.now - start
    var after = rusage()
    getrusage(RUSAGE_SELF, &after)
    func ms(_ time: timeval) -> Double { Double(time.tv_sec) * 1000 + Double(time.tv_usec) / 1000 }
    let cpu = ms(after.ru_utime) + ms(after.ru_stime) - ms(before.ru_utime) - ms(before.ru_stime)
    print("TIME \(name) cpu_ms \(Int(cpu)) wall_ms \(Int(wall / .milliseconds(1))) \(answer)")
}

func timeLaunchQueries(_ folder: URL) throws {
    let model = PerfHistory.model
    for round in 1...3 {
        let database = try RecallDatabase.open(in: folder, keyStore: PerfKeys())
        let store = database.embeddings
        if round == 1 {
            let lookups = [
                "DELETE FROM transcript_embeddings WHERE model NOT IN ('a', 'b')",
                "DELETE FROM moment_embeddings WHERE model NOT IN ('a', 'b')",
                "SELECT count(DISTINCT transcript_id) FROM transcript_embeddings WHERE model = 'a'",
            ]
            for lookup in lookups {
                let plan = try database.database.prepare("EXPLAIN QUERY PLAN \(lookup)")
                while try plan.step() {
                    print("PLAN \(lookup.prefix(60)) => \(plan.string(at: 3) ?? "")")
                }
            }
        }
        print("ROUND \(round)")
        try timed("moments.count") { "\(try database.moments.count())" }
        for kind in EmbeddedKind.allCases {
            try timed("deleteVectors \(kind.table)") {
                let statement = try database.database.prepare(
                    "DELETE FROM \(kind.table) WHERE model NOT IN (?, ?)"
                )
                try statement.bind(model, at: 1)
                try statement.bind(EmbeddingStore.failureModel(for: model), at: 2)
                _ = try statement.step()
                return "deleted \(database.database.changes)"
            }
        }
        var mark: PendingWatermark?
        try timed("watermark first") {
            mark = try store.watermark(model: model, from: nil)
            return ""
        }
        try timed("watermark again") {
            mark = try store.watermark(model: model, from: mark)
            return ""
        }
        try timed("counts") { "\(try store.counts(model: model))" }
        try timed("databaseBytes") { "\(try database.databaseBytes())" }
        try timed("used pages only") {
            func number(_ name: String) throws -> Int64 {
                let row = try database.database.prepare("PRAGMA \(name)")
                return try row.step() ? row.int64(at: 0) : 0
            }
            let used = try number("page_count") - number("freelist_count")
            return "\(used * (try number("page_size")))"
        }
        try timed("mediaFilePaths") { "\(try database.mediaFilePaths().count)" }
    }
}

let arguments = CommandLine.arguments
if arguments.count == 3, arguments[1] == "time" {
    try timeLaunchQueries(URL(fileURLWithPath: arguments[2], isDirectory: true))
    exit(0)
}
guard arguments.count == 4, let days = Int(arguments[2]), let perDay = Int(arguments[3]) else {
    exit(64)
}
let target = URL(fileURLWithPath: arguments[1], isDirectory: true)
guard target.path.contains("/recalljob.") else { exit(64) }
try PerfHistory.generate(in: target, days: days, perDay: perDay)
