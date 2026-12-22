import CryptoKit
import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import SQLCipher

@testable import RecallStorage

struct PerfKeys: KeyStore, Sendable {
    func readKey(named name: KeyName) throws -> Data? {
        Data((0..<32).map { UInt8(truncatingIfNeeded: $0 &+ name.rawValue.count) })
    }
    func addKey(_ key: Data, named name: KeyName) throws -> Bool { false }
}

struct PerfEngine: EmbeddingEngine {
    static let model = "perf-standin@00000000"
    let modelID = PerfEngine.model
    static let size =
        ProcessInfo.processInfo.environment["PERF_DIMENSIONS"].flatMap(Int.init) ?? 384
    let dimensions = PerfEngine.size
    let maxCharacters = 1_200
    func prepare() async throws {}
    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        texts.map { PerfText.vector(seed: TextBlocks.hash($0)) }
    }
    func knownWords(_ words: [String]) async throws -> Set<String>? { [] }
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
    static let english: [String] = {
        guard ProcessInfo.processInfo.environment["PERF_ENGLISH"] != nil else { return [] }
        let everyday = """
            the and for with from this that will next team week plan notes today meeting design \
            review budget project update draft final launch travel invoice customer schedule \
            report quarterly garden kitchen flight hotel recipe lesson music photo family school \
            weather morning coffee dinner market store price order ticket museum summer winter \
            window color paper letter answer question history science number figure table chart \
            sketch layout button screen photo folder message reply thread comment change release \
            check list first second third early later before after around under between together \
            simple clear short longer better about other every little large small quick quiet
            """
        let start = everyday.split(separator: " ").map(String.init)
        let all = (try? String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8)) ?? ""
        let rest = all.split(separator: "\n").filter { word in
            (4...8).contains(word.count) && word.allSatisfy { $0.isLowercase && $0.isASCII }
        }
        var random = PerfRandom(state: 11)
        return start + rest.shuffled(using: &random).map(String.init)
    }()
    static let words: [String] = (0..<40_000).map { index in
        if !english.isEmpty { return english[index % english.count] }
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

    static let mix: (base: Float, topic: Float, own: Float, spike: Float) =
        PerfEngine.size < 384 ? (0.43, 0.57, 0.70, 0.45) : (0.74, 0.45, 0.50, 0.50)
    static let base: [Float] = {
        var vector = noise(seed: 0xBA5E)
        vector[7] = mix.spike
        return unit(vector)
    }()
    static let topics: [[Float]] = (0..<16).map { noise(seed: 0x70_0000 + UInt64($0)) }

    static func unit(_ raw: [Float]) -> [Float] {
        let length = raw.reduce(Float(0)) { $0 + $1 * $1 }.squareRoot()
        return raw.map { $0 / length }
    }

    static func noise(seed: UInt64) -> [Float] {
        var random = PerfRandom(state: seed)
        return unit((0..<PerfEngine.size).map { _ in Float.random(in: -1...1, using: &random) })
    }

    static func vector(seed: UInt64) -> [Float] {
        let own = noise(seed: seed)
        let topic = topics[Int(seed % UInt64(topics.count))]
        return unit(
            own.indices.map { mix.base * base[$0] + mix.topic * topic[$0] + mix.own * own[$0] }
        )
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
        var random = PerfRandom(state: 7)
        var pool = (0..<400).map { _ in PerfText.block(&random) }
        let vectors = (0..<32_768).map { VectorBlob.encode(PerfText.vector(seed: UInt64($0 + 1))) }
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
            if days - day <= 14 {
                try database.inTransaction { try addVideo(database, day: day, days: days, now: now) }
            }
            if day % 100 == 99 { print("day \(day + 1) \(ContinuousClock.now - clock)") }
        }
        try raw.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        print(
            "GENERATED days \(days) moments \(try database.moments.count()) speech",
            "\(try database.transcripts.count()) MB \(size(folder)) in \(ContinuousClock.now - clock)"
        )
    }

    private static func addVideo(_ database: RecallDatabase, day: Int, days: Int, now: Date) throws
    {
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

    static func newest(_ database: RecallDatabase) throws -> Date {
        let statement = try database.database.prepare(
            "SELECT max(coalesce(updated_at, timestamp)) FROM moments WHERE app_name != 'Live'"
        )
        guard try statement.step() else { return Date() }
        return statement.date(at: 0)
    }
}

final class PerfTrace: @unchecked Sendable {
    static let shared = PerfTrace()
    private let lock = NSLock()
    private var total: [String: (calls: Int, ms: Double, worst: Double)] = [:]

    func start(_ database: RecallDatabase) {
        sqlite3_trace_v2(
            database.database.handle,
            UInt32(SQLITE_TRACE_PROFILE),
            { _, _, statement, nanoseconds in
                guard let statement, let nanoseconds,
                    let text = sqlite3_sql(OpaquePointer(statement))
                else { return 0 }
                let ms = Double(nanoseconds.load(as: Int64.self)) / 1e6
                PerfTrace.shared.note(String(cString: text), ms)
                return 0
            },
            nil
        )
    }

    func stop(_ database: RecallDatabase) {
        sqlite3_trace_v2(database.database.handle, 0, nil, nil)
    }

    private func note(_ sql: String, _ ms: Double) {
        lock.withLock {
            var entry = total[sql] ?? (0, 0, 0)
            entry.calls += 1
            entry.ms += ms
            entry.worst = max(entry.worst, ms)
            total[sql] = entry
        }
    }

    func take() -> [(sql: String, calls: Int, ms: Double, worst: Double)] {
        lock.withLock {
            defer { total = [:] }
            let entries = total.map { entry in
                (
                    sql: entry.key,
                    calls: entry.value.calls,
                    ms: entry.value.ms,
                    worst: entry.value.worst
                )
            }
            return entries.sorted { $0.ms > $1.ms }
        }
    }
}

final class PerfProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var waits: [String: [Double]] = [:]
    private var errors: [String: Int] = [:]
    private var stopped = false
    private let group = DispatchGroup()

    func every(_ microseconds: UInt32, _ name: String, _ body: @escaping () throws -> Void) {
        group.enter()
        Thread.detachNewThread { [self] in
            while !lock.withLock({ stopped }) {
                let start = ContinuousClock.now
                var failure: String?
                do { try body() } catch { failure = "\(error)" }
                let ms = (ContinuousClock.now - start) / .milliseconds(1)
                lock.withLock {
                    waits[name, default: []].append(ms)
                    if let failure { errors["\(name): \(failure)", default: 0] += 1 }
                }
                usleep(microseconds)
            }
            group.leave()
        }
    }

    func finish() -> [String] {
        lock.withLock { stopped = true }
        group.wait()
        var lines = waits.sorted { $0.key < $1.key }.map { name, values in
            let sorted = values.sorted()
            return String(
                format: "  WAIT\t%@\tworst\t%.0f\tmedian\t%.1f\tcalls\t%d",
                name as NSString,
                sorted.last ?? 0,
                sorted[sorted.count / 2],
                sorted.count
            )
        }
        lines += errors.map { "  ERROR\t\($0.value)\t\($0.key)" }
        return lines
    }
}
