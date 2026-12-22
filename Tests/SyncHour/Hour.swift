import Foundation
import RecallCore
import RecallEmbeddings
import RecallScreen

@testable import RecallKit
@testable import RecallStorage

let day0 = Date(timeIntervalSince1970: 1_800_000_000)

struct FixedKeys: KeyStore, Sendable {
    func readKey(named name: KeyName) throws -> Data? {
        Data((0..<32).map { UInt8(truncatingIfNeeded: $0 &+ name.rawValue.count) })
    }
    func addKey(_ key: Data, named name: KeyName) throws -> Bool { false }
}

struct HashEngine: EmbeddingEngine {
    let modelID = "perf-384"
    let dimensions = 384
    let maxCharacters = 1_200
    func prepare() async throws {}
    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        texts.map { text in
            var random = Seeded(state: text.utf8.reduce(7) { $0 &* 31 &+ UInt64($1) })
            return (0..<384).map { _ in Float(random.next() % 1_000) / 1_000 }
        }
    }
}

func opened(_ folder: URL, _ mode: String) throws -> RecallDatabase {
    let database = try RecallDatabase.open(in: folder, keyStore: FixedKeys())
    try database.database.execute("PRAGMA synchronous = \(mode)")
    return database
}

func milliseconds(_ body: () throws -> Void) rethrows -> Double {
    let start = DispatchTime.now().uptimeNanoseconds
    try body()
    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
}

final class Searches: @unchecked Sendable {
    private let lock = NSLock()
    private var times: [Double] = []
    private var over = false
    private let ended = DispatchSemaphore(value: 0)

    init(_ database: RecallDatabase, gap: TimeInterval) {
        Thread.detachNewThread { [self] in
            var random = Seeded(state: 99)
            while !lock.withLock({ over }) {
                let words = (0..<2).map { _ in
                    ScreenMaker.words[Int(random.next() % UInt64(ScreenMaker.words.count))]
                }
                let time = milliseconds {
                    _ = try? database.moments.search(words.joined(separator: " "))
                }
                lock.withLock { times.append(time) }
                Thread.sleep(forTimeInterval: gap)
            }
            ended.signal()
        }
    }

    func stop() -> [Double] {
        lock.withLock { over = true }
        ended.wait()
        return lock.withLock { times }
    }
}

func hour(_ mode: String, ticks: Int, pace: Double) async throws {
    let folder = try scratch("hour")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try opened(folder, mode)
    let reader = try opened(folder, mode)
    let feed = Feed()
    let pipeline = CapturePipeline(
        provider: feed,
        store: database.moments,
        exclusions: .defaults,
        shortestUpdateGap: 30
    )
    let indexer = EmbeddingIndexer(
        database: database,
        engine: HashEngine(),
        battery: BatteryCheck { false }
    )
    var random = Seeded(state: 5)
    let words = ScreenMaker.words
    let searches = Searches(reader, gap: pace == 0 ? 0.25 : 5)
    var saves: [Double] = []
    var other: [Double] = []
    let before = Usage.of()
    let block = ticks / 10
    var maker = ScreenMaker(.document)
    let began = Date()
    var late: [Double] = []
    for tick in 0..<ticks {
        if pace > 0 {
            late.append(-began.addingTimeInterval(Double(tick) * pace).timeIntervalSinceNow)
        }
        if tick % block == 0 {
            let order: [Scene] = [
                .document, .chat, .code, .document, .scroll, .terminal, .document, .chat, .scroll,
                .code,
            ]
            maker = ScreenMaker(order[tick / block % 10], serial: tick / block)
        }
        let at = day0.addingTimeInterval(Double(tick) * 2)
        feed.current = maker.next(at: at)
        var saved = false
        let time = try milliseconds {
            switch try pipeline.captureOnce() {
            case .saved, .updated: saved = true
            default: break
            }
        }
        if saved { saves.append(time) }
        if tick % 15 == 14 {
            other.append(
                try milliseconds {
                    let audio = try database.audioSegments.insert(
                        AudioSegment(
                            stream: .mic,
                            file: "media/audio/x/\(tick).m4a.enc",
                            startedAt: at,
                            endedAt: at.addingTimeInterval(30),
                            bytes: 90_000
                        )
                    )
                    for part in 0..<3 {
                        let text = (0..<14).map { _ in
                            words[Int(random.next() % UInt64(words.count))]
                        }
                        _ = try database.transcripts.insert(
                            TranscriptRecord(
                                audioSegmentID: audio.id,
                                stream: .mic,
                                startedAt: at.addingTimeInterval(Double(part) * 10),
                                endedAt: at.addingTimeInterval(Double(part) * 10 + 9),
                                text: text.joined(separator: " ")
                            )
                        )
                    }
                }
            )
        }
        if tick % 150 == 149 {
            other.append(
                try milliseconds {
                    _ = try database.insertVideo(
                        VideoSegment(
                            displayID: 1,
                            file: "media/video/x/\(tick).mp4.enc",
                            startedAt: at,
                            endedAt: at.addingTimeInterval(300),
                            bytes: 1_000_000,
                            width: 1_280,
                            height: 832
                        ),
                        frames: (0..<100).map {
                            PendingFrame(
                                capturedAt: at.addingTimeInterval(Double($0) * 3),
                                offsetMilliseconds: $0 * 3_000
                            )
                        }
                    )
                }
            )
            _ = try await indexer.indexAll(now: { at.addingTimeInterval(61) })
        }
        if pace > 0 {
            let next = began.addingTimeInterval(Double(tick + 1) * pace)
            try await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow)))
        }
    }
    let after = Usage.of()
    let found = searches.stop()
    say(
        "\(pace > 0 ? "paced" : "fast") \(mode) hours \(f(Double(ticks) / 1_800, 2)): "
            + "disk_MB \(f(after.diskWrites - before.diskWrites)) logical_MB \(f(after.logicalWrites - before.logicalWrites)) "
            + "cpu_s \(f(after.cpu - before.cpu, 2)) saves \(saves.count) save_ms \(spread(saves)) "
            + "| other_ms \(spread(other)) | searches \(found.count) search_ms \(spread(found)) "
            + "| late_s \(spread(late)) over_1s \(late.filter { $0 > 1 }.count)"
    )
}

func keepSaving(_ folder: URL, _ mode: String, log: URL) throws {
    let database = try opened(folder, mode)
    let files = try EncryptedFileStore(
        dataDirectory: folder,
        key: DatabaseKey.random(),
        playbackFolder: folder.appendingPathComponent("playback")
    )
    FileManager.default.createFile(atPath: log.path, contents: nil)
    let confirmed = try FileHandle(forWritingTo: log)
    var maker = ScreenMaker(.document)
    for index in 0..<100_000 {
        let at = day0.addingTimeInterval(Double(index) * 2)
        let screen = maker.next(at: at)
        let moment = Moment(
            timestamp: at,
            appName: "Notes",
            bundleID: "com.apple.Notes",
            windowTitle: "Page",
            text: screen.text,
            source: .accessibility
        )
        try database.moments.insert(moment)
        try confirmed.write(contentsOf: Data("M \(moment.id.uuidString)\n".utf8))
        if index % 4 == 0 {
            let path = try files.write(
                Data(repeating: 7, count: 60_000),
                kind: .audio,
                startedAt: at,
                fileExtension: "m4a"
            )
            _ = try database.audioSegments.insert(
                AudioSegment(stream: .mic, file: path, startedAt: at, endedAt: at, bytes: 60_000)
            )
            try confirmed.write(contentsOf: Data("C \(path)\n".utf8))
        }
        usleep(100_000)
    }
}

func compare(_ folder: URL, log: URL, confirmed: Int, name: String) throws {
    let database: RecallDatabase
    do {
        database = try RecallDatabase.open(in: folder, keyStore: FixedKeys())
        let check = try database.database.prepare("PRAGMA integrity_check(3)")
        var answers: [String] = []
        while try check.step() { answers.append(check.string(at: 0) ?? "") }
        guard answers == ["ok"] else {
            say("crash \(name): DAMAGED \(answers.joined(separator: "; ").prefix(200))")
            return
        }
    } catch {
        say("crash \(name): DAMAGED \(error)")
        return
    }
    let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").prefix(
        confirmed
    )
    let statement = try database.database.prepare("SELECT id FROM moments")
    var moments: Set<String> = []
    while try statement.step() { moments.insert(statement.string(at: 0) ?? "") }
    let clips = try database.mediaFilePaths()
    var lostMoments = 0
    var lostClips = 0
    var clipsLeftAlone = 0
    for line in lines {
        let value = String(line.dropFirst(2))
        if line.hasPrefix("M") {
            if !moments.contains(value) { lostMoments += 1 }
        } else if !clips.contains(value) {
            lostClips += 1
            let path = folder.appendingPathComponent(value).path
            if FileManager.default.fileExists(atPath: path) { clipsLeftAlone += 1 }
        }
    }
    say(
        "crash \(name): confirmed \(lines.count) lost_texts \(lostMoments) lost_clip_entries \(lostClips) "
            + "good_clips_without_entry \(clipsLeftAlone)"
    )
}
