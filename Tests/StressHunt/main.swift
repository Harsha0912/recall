import Darwin
import Foundation
import RecallCore
import RecallKit
@testable import RecallStorage

setlinebuf(stdout)
let args = CommandLine.arguments
let command = args[1]
let dir = URL(fileURLWithPath: args[2])
precondition(dir.path.contains("recall-hunt-data"))

final class Keys: KeyStore, @unchecked Sendable {
    func readKey(named name: KeyName) throws -> Data? {
        Data((0..<32).map { UInt8(truncatingIfNeeded: $0 + name.rawValue.count) })
    }
    func addKey(_ key: Data, named name: KeyName) throws -> Bool { false }
}

struct RNG: RandomNumberGenerator {
    var s: UInt64
    mutating func next() -> UInt64 {
        s &+= 0x9E37_79B9_7F4A_7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
var rng = RNG(s: UInt64(args.count > 5 ? args[5] : "7") ?? 7)
let syllables = ["ka", "lo", "mi", "ra", "ten", "vo", "shi", "bra", "qu", "del", "por", "sun", "ex", "ti", "gan", "wu"]
let words: [String] = (0..<40_000).map { i in
    var n = i, w = ""
    repeat { w += syllables[n % 16]; n /= 16 } while n > 0
    return w + (i % 3 == 0 ? "s" : "")
}
func word() -> String {
    let u = Double.random(in: 0..<1, using: &rng)
    return words[Int(pow(Double(words.count), u)) - 1]
}
func line() -> String { (0..<Int.random(in: 5...14, using: &rng)).map { _ in word() }.joined(separator: " ") + "\n" }
let apps = ["Safari", "Notes", "Mail", "Xcode", "Slack", "Terminal", "Preview", "Figma", "Calendar", "Messages"]
let day: TimeInterval = 86_400
func open() throws -> RecallDatabase { try RecallDatabase.open(in: dir, keyStore: Keys()) }
func moment(_ at: Date, _ text: String) -> Moment {
    let a = apps[Int.random(in: 0..<apps.count, using: &rng)]
    return Moment(timestamp: at, appName: a, bundleID: "test.\(a)", windowTitle: word() + " " + word(),
        url: a == "Safari" ? "https://example.test/\(word())/\(word())" : nil, text: text, source: .accessibility)
}
func ms(_ name: String, _ body: () throws -> Any) {
    let t = ContinuousClock.now
    do { let r = try body(); print(name.padding(toLength: 40, withPad: " ", startingAt: 0), Int((ContinuousClock.now - t) / .milliseconds(1)), "ms ", "\(r)".prefix(170)) }
    catch { print("\(name) FAILED after \((ContinuousClock.now - t)): \(error)") }
}
func size() -> String {
    ["", "-wal"].map { s in
        let a = try? FileManager.default.attributesOfItem(atPath: dir.path + "/recall.db" + s)
        return "\(((a?[.size] as? NSNumber)?.int64Value ?? 0) / 1_000_000) MB"
    }.joined(separator: " + wal ")
}
let model = "bge-test"
func videoRow(_ start: Date, _ file: String, bytes: Int) -> VideoSegment {
    VideoSegment(displayID: 1, file: file, startedAt: start, endedAt: start.addingTimeInterval(300), bytes: bytes, width: 1920, height: 1080)
}

func generate(days: Int, perDay: Int) throws {
    let db = try open()
    let start = Date().addingTimeInterval(-Double(days) * day)
    var pool = (0..<400).map { _ in (0..<6).map { _ in line() }.joined() }
    let t = ContinuousClock.now
    for d in 0..<days {
        for _ in 0..<40 { pool[Int.random(in: 0..<400, using: &rng)] = (0..<6).map { _ in line() }.joined() }
        try db.inTransaction {
            let base = start.addingTimeInterval(Double(d) * day)
            let gap = 36_000.0 / Double(perDay)
            let addVec = try db.database.prepare("INSERT OR IGNORE INTO embedding_vectors (chunk_key, vector) VALUES (randomblob(16), randomblob(768))")
            let link = try db.database.prepare("INSERT INTO moment_embeddings (moment_rowid, model, chunk, vector, vector_id) VALUES (?, ?, 0, zeroblob(0), ?)")
            for i in 0..<perDay {
                let at = base.addingTimeInterval(Double(i) * gap)
                var m = moment(at, pool[Int.random(in: 0..<400, using: &rng)] + line() + line() + line())
                m.updatedAt = at.addingTimeInterval(gap * 0.8)
                try db.moments.insert(m)
                let row = try db.moments.rowID(for: m.id)!
                try addVec.reset(); _ = try addVec.step()
                let vec = db.database.lastInsertRowID
                try link.reset(); try link.bind(row, at: 1); try link.bind(model, at: 2); try link.bind(vec, at: 3); _ = try link.step()
                if i % 2 == 0 {
                    _ = try db.transcripts.insert(TranscriptRecord(audioSegmentID: nil, stream: i % 4 == 0 ? .mic : .system, startedAt: at, endedAt: at.addingTimeInterval(8), speaker: "Speaker \(i % 5)", text: line()))
                }
            }
            if days - d <= 60 {
                for s in 0..<120 {
                    let at = base.addingTimeInterval(Double(s) * 300)
                    let v = try db.video.insertSegment(videoRow(at, "media/video/x/\(UUID().uuidString).mp4.rcl", bytes: 3_000_000))
                    for f in 0..<100 {
                        let c = at.addingTimeInterval(Double(f) * 3)
                        try db.video.insertFrame(FrameRecord(capturedAt: c, displayID: 1, videoSegmentID: v.id!, offsetMilliseconds: f * 3000, momentRowID: try db.moments.rowID(atOrBefore: c)))
                    }
                }
            }
        }
        if d % 100 == 0 { print("day \(d) \(size()) \(ContinuousClock.now - t)") }
    }
    print("generated \(try db.moments.count()) moments, \(try db.transcripts.count()) transcripts, \(size())")
}

final class Probe: @unchecked Sendable {
    var worst: [String: Double] = [:]
    var errors: [String: Int] = [:]
    var stop = false
    let lock = NSLock()
    func note(_ name: String, _ body: () throws -> Void) {
        let t = ContinuousClock.now
        var failure: String?
        do { try body() } catch { failure = "\(name): \(error)" }
        let took = (ContinuousClock.now - t) / .milliseconds(1)
        lock.withLock {
            worst[name] = max(worst[name] ?? 0, took)
            if let failure { errors[failure, default: 0] += 1 }
        }
    }
}
func underLoad(_ db: RecallDatabase, _ name: String, _ body: () throws -> Any) {
    let probe = Probe()
    let group = DispatchGroup()
    let other = try! open()
    func loop(_ gap: UInt32, _ work: @escaping () -> Void) {
        group.enter()
        Thread.detachNewThread { while !probe.stop { work(); usleep(gap) }; group.leave() }
    }
    loop(250_000) { probe.note("save on the app connection") { try db.moments.insert(Moment(timestamp: Date(), appName: "Live", bundleID: "live", windowTitle: "t", url: nil, text: "live text \(UUID())", source: .accessibility)) } }
    loop(250_000) { probe.note("schemaVersion (main thread)") { _ = try db.schemaVersion() } }
    loop(250_000) { probe.note("save from another process") { try other.moments.insert(Moment(timestamp: Date(), appName: "Other", bundleID: "other", windowTitle: "t", url: nil, text: "other \(UUID())", source: .accessibility)) } }
    usleep(500_000)
    ms(name, body)
    usleep(500_000)
    probe.stop = true
    group.wait()
    for (k, v) in probe.worst.sorted(by: { $0.key < $1.key }) { print("    worst wait, \(k): \(Int(v)) ms") }
    for (k, v) in probe.errors { print("    ERROR x\(v) \(k)") }
}

func ops() throws {
    let now = Date()
    var held: RecallDatabase?
    ms("open") { held = try open(); return size() }
    let db = held!
    ms("moment count") { try db.moments.count() }
    for q in [words[0], words[3], words[900], words[30_000], "\(words[5]) \(words[80])", "ka"] {
        ms("search '\(q)'") { try db.moments.search(q, limit: 20).count }
    }
    ms("search prefix 'k*'") { try db.moments.search("k*", limit: 20).count }
    ms("search common word, last day") { try db.moments.search(words[0], limit: 20, since: now - day).count }
    ms("speech search") { try db.transcripts.search(words[3], limit: 20).count }
    ms("moments last 10 min") { try db.moments.moments(from: now - 600, to: now).count }
    ms("moments an hour, first day") { try db.moments.moments(from: now - 1000 * day, to: now - 1000 * day + 3600).count }
    ms("transcript last 10 min") { try db.transcripts.segments(from: now - 600, to: now).count }
    ms("recent moments page") { try db.moments.recentMoments(from: .distantPast, to: now, limit: 50).count }
    ms("app names (search filters)") { try db.moments.appNames(limit: 100).count }
    ms("speaker names (search filters)") { try db.transcripts.speakerNames(limit: 100).count }
    ms("window visits, last hour") { try db.moments.windowVisits(from: now - 3600, to: now, limit: 50).count }
    ms("today summary") { try TodaySummary.read(from: db.moments).line }
    ms("frames last hour of video") { try db.video.frames(from: now - day, to: now).count }
    ms("index counts") { try db.embeddings.counts(model: model).pendingMoments }
    ms("pending moments") { try db.embeddings.pendingMoments(model: model, settledBefore: now, limit: 16).count }
    ms("watermark") { try db.embeddings.watermark(model: model, from: nil).momentRowID }
    ms("vector scan") { var n = 0; try db.embeddings.forEachMomentVector(model: model, filter: VectorFilter()) { _ in n += 1 }; return n }
    ms("database bytes") { try db.databaseBytes() }
    ms("storage usage") { try StorageUsage.measure(dataDirectory: dir, database: db).sizes.total }
}
func clean(textDays: Int) throws {
    let db = try open()
    if let flag = ProcessInfo.processInfo.environment["HUNT_FULL_AFTER_OPEN"] {
        _ = try open()
        FileManager.default.createFile(atPath: flag, contents: nil)
    }
    underLoad(db, "baseline, no cleanup") { sleep(3); return "" }
    underLoad(db, "delete last 10 minutes") {
        let r = try db.deleteRecords(from: Date() - 600, to: .distantFuture, discardPendingIn: MediaFolder(dataDirectory: dir))
        return "moments \(r.moments) purged \(r.purged)"
    }
    for (label, days) in [("a normal cleanup, one day of text", textDays), ("cleanup again, a day later", textDays - 1)] {
        underLoad(db, label) {
            let job = RetentionJob(database: db, mediaFolder: MediaFolder(dataDirectory: dir), policy: RetentionPolicy(videoDays: 60, audioDays: 60, textDays: days, budgetBytes: 500_000_000_000))
            let r = try job.run()
            return "text \(r.textRecords) errors \(r.fileErrors.count) \(size())"
        }
    }
    if args.count > 4 {
        underLoad(db, "cleanup down to \(args[4]) days") {
            let r = try RetentionJob(database: db, mediaFolder: MediaFolder(dataDirectory: dir), policy: RetentionPolicy(videoDays: 28, audioDays: 28, textDays: Int(args[4])!, budgetBytes: 500_000_000_000)).run()
            return "text \(r.textRecords) \(size())"
        }
    }
}

func work() throws {
    let db = try open()
    let files = try EncryptedFileStore.open(in: dir, keyStore: Keys())
    var n = 0
    while true {
        n += 1
        let now = Date()
        do {
            var m = moment(now, "ack\(UUID().uuidString.prefix(8)) " + line() + line() + line())
            try db.moments.insert(m); print("m \(m.id)")
            let old = m
            m.text += line(); m.updatedAt = now + 1
            if try db.moments.update(m, replacing: old) { print("u \(m.id) \(m.text.utf8.count)") }
            let path = try files.write(Data(repeating: UInt8(n & 255), count: 200_000), kind: .video, startedAt: now, fileExtension: "mp4")
            let bytes = try EncryptedFileStore.size(of: files.folder.url(for: path))
            let row = MediaRow.video(VideoSegment(displayID: 1, file: path, startedAt: now, endedAt: now + 1, bytes: bytes, width: 1, height: 1), frames: (0..<20).map { PendingFrame(capturedAt: now + Double($0) / 20, offsetMilliseconds: $0 * 50) })
            if n % 5 == 0 { try PendingMediaRows.keep(row, in: files); print("p \(path)") } else { try db.insert(row); print("v \(path)") }
            if n % 7 == 0 { let r = try MediaSweep(database: db, mediaFolder: files.folder, mediaFiles: LazyMediaFiles { files }).run(); if r.lost > 0 || !r.errors.isEmpty { print("! sweep lost \(r.lost) \(r.errors)") } }
            if let pending = try db.embeddings.pendingMoments(model: model, settledBefore: .distantFuture, limit: 1).first {
                _ = try db.embeddings.save([ChunkVector(key: EmbeddingStore.chunkKey(model: model, text: pending.moment.text), vector: [Float](repeating: 0.1, count: 384))], for: pending, model: model)
            }
            if n % 25 == 0 { _ = try db.purgeDeletedContent() }
        } catch { print("! \(error)"); usleep(200_000) }
    }
}
func check() throws {
    let db = try open()
    let files = try EncryptedFileStore.open(in: dir, keyStore: Keys())
    let sweep = try MediaSweep(database: db, mediaFolder: files.folder, mediaFiles: LazyMediaFiles { files }).run()
    func one(_ sql: String) throws -> String { let s = try db.database.prepare(sql); return try s.step() ? s.string(at: 0) ?? "nil" : "none" }
    var bad = 0
    func expect(_ ok: Bool, _ what: String) { if !ok { bad += 1; print("BAD \(what)") } }
    expect(try one("PRAGMA integrity_check") == "ok", "integrity")
    expect(try one("PRAGMA foreign_key_check") == "none", "foreign keys")
    for t in ["moments_fts", "transcripts_fts"] { do { try db.database.execute("INSERT INTO \(t)(\(t), rank) VALUES ('integrity-check', 1)") } catch { expect(false, "\(t) \(error)") } }
    let known = try db.mediaFilePaths()
    let acks = try String(contentsOfFile: args[3], encoding: .utf8).split(separator: "\n").map { $0.split(separator: " ") }
    var seen = 0
    for a in acks where a.count >= 2 {
        switch a[0] {
        case "m": seen += 1; expect(try db.moments.rowID(for: UUID(uuidString: String(a[1]))!) != nil, "lost moment \(a[1])")
        case "u": let m = try db.moments.storedRow(id: UUID(uuidString: String(a[1]))!); expect((m?.moment.text.utf8.count ?? 0) >= Int(a[2])!, "lost update")
        case "v", "p": expect(known.contains(String(a[1])), "lost media row \(a[1])"); expect((try? files.read(String(a[1]))) != nil, "unreadable media \(a[1])")
        default: break
        }
    }
    expect(Set(known).count == Int(try one("SELECT count(*) FROM video_segments")), "duplicate media rows")
    print("checked \(seen) moments, \(known.count) media, sweep recovered \(sweep.recovered) lost \(sweep.lost) errors \(sweep.errors.count), bad \(bad)")
    exit(bad == 0 ? 0 : 1)
}
func holdLock(seconds: UInt32, sql: String) throws {
    let db = try open()
    try db.database.execute(sql); print("locked"); sleep(seconds); try db.database.execute("COMMIT"); print("released")
}
switch command {
case "gen": try generate(days: Int(args[3])!, perDay: Int(args[4])!)
case "ops": try ops()
case "clean": try clean(textDays: Int(args[3])!)
case "work": try work()
case "open":
    let t = ContinuousClock.now
    do { let db = try open(); print("opened, \(try db.moments.count()) moments, \(ContinuousClock.now - t)") }
    catch { print("OPEN FAILED after \(ContinuousClock.now - t): \(error)"); exit(1) }
case "check": try check()
case "lock": try holdLock(seconds: UInt32(args[3])!, sql: args[4])
default: fatalError()
}
