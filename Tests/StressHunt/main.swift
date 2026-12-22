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

let fixed = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
func media(_ files: EncryptedFileStore, _ kind: MediaKind, _ at: Date) throws -> MediaRow {
    let path = try files.write(Data(repeating: 7, count: 40_000), kind: kind, startedAt: at, fileExtension: kind == .video ? "mp4" : "m4a")
    let bytes = try EncryptedFileStore.size(of: files.folder.url(for: path))
    if kind == .audio { return .audio(AudioSegment(stream: .mic, file: path, startedAt: at, endedAt: at + 5, bytes: bytes)) }
    return .video(VideoSegment(displayID: 1, file: path, startedAt: at, endedAt: at + 5, bytes: bytes, width: 1, height: 1), frames: (0..<5).map { PendingFrame(capturedAt: at + Double($0), offsetMilliseconds: $0 * 1000) })
}
func path(_ row: MediaRow) -> String { switch row { case .audio(let s): s.file; case .video(let s, _): s.file } }
func prepare() throws {
    let db = try open(), files = try EncryptedFileStore.open(in: dir, keyStore: Keys())
    for d in [40.0, 39, 2, 1] {
        for i in 0..<20 {
            let m = moment(fixed - d * day + Double(i) * 60, "base " + line() + line() + line())
            try db.moments.insert(m); print("base \(d > 30 ? "old" : "keep") m \(m.id)")
        }
        for kind in [MediaKind.video, .audio] { let r = try media(files, kind, fixed - d * day); try db.insert(r); print("base \(d > 30 ? "old" : "keep") f \(path(r))") }
    }
    _ = try db.purgeDeletedContent()
    if args.contains("old-schema") { try db.database.execute("BEGIN IMMEDIATE; DROP TABLE away; DROP TABLE pins; PRAGMA user_version = 6; COMMIT") }
}
func script() throws {
    let now = Date()
    var db: RecallDatabase!, files: EncryptedFileStore!
    func step(_ name: String, _ body: () throws -> Void) {
        for attempt in 1...400 {
            do { try body(); print("ok \(name)"); return } catch { print("! \(name) try \(attempt): \(error)".prefix(300)) }
        }
        print("STUCK \(name)")
    }
    step("open") { if args.contains("slow-open") { usleep(1_100_000) }; db = try open(); files = try EncryptedFileStore.open(in: dir, keyStore: Keys()) }
    guard db != nil, files != nil else { return }
    var m = moment(now - 120, "first " + line() + line())
    step("insert") { try db.moments.insert(m); print("recent m \(m.id)") }
    step("update") { var grown = m; grown.text += "grown " + line(); grown.updatedAt = now - 100; guard try db.moments.update(grown, replacing: m) else { throw CocoaError(.coderInvalidValue) }; m = grown; print("recent t \(m.id) \(m.text.utf8.count)") }
    step("video") { let r = try media(files, .video, now - 90); do { try db.insert(r) } catch { try? files.delete(path(r)); throw error }; print("recent f \(path(r))") }
    step("audio") { let r = try media(files, .audio, now - 80); do { try db.insert(r) } catch { try? files.delete(path(r)); throw error }; print("recent f \(path(r))") }
    step("deferred") { let r = try media(files, .video, now - 70); do { try PendingMediaRows.keep(r, in: files) } catch { try? files.delete(path(r)); throw error }; print("recent f \(path(r))") }
    step("index") {
        for p in try db.embeddings.pendingMoments(model: model, settledBefore: .distantFuture, limit: 3) {
            _ = try db.embeddings.save([ChunkVector(key: EmbeddingStore.chunkKey(model: model, text: p.moment.text), vector: [Float](repeating: 0.1, count: 384))], for: p, model: model)
        }
    }
    step("sweep") {
        let r = try MediaSweep(database: db, mediaFolder: files.folder, mediaFiles: LazyMediaFiles { files }).run()
        if r.lost > 0 { print("LOST \(r.lost)") }
        if let e = r.errors.first { throw CocoaError(.fileReadUnknown, userInfo: ["why": e]) }
    }
    print("begin delete")
    step("delete") { let r = try RecentDeleter(database: db, mediaFolder: files.folder).deleteLast(minutes: 10); if r.hasFailures { print("told \(r.fileErrors.count) \(r.records.backupErrors.count)") } }
    print("begin cleanup")
    step("cleanup") { let r = try RetentionJob(database: db, mediaFolder: files.folder, policy: RetentionPolicy(videoDays: 30, audioDays: 30, textDays: 30, budgetBytes: 50_000_000_000)).run(); if !r.fileErrors.isEmpty { print("told \(r.fileErrors.count)") } }
    let last = moment(Date(), "last " + line())
    step("after") { try db.moments.insert(last); print("last m \(last.id)") }
}
func verify(_ base: String, _ log: String) throws -> [String] {
    var bad: [String] = []
    let db = try open(), files = try EncryptedFileStore.open(in: dir, keyStore: Keys())
    func one(_ sql: String) throws -> String { let s = try db.database.prepare(sql); return try s.step() ? s.string(at: 0) ?? "nil" : "none" }
    let sweep = try MediaSweep(database: db, mediaFolder: files.folder, mediaFiles: LazyMediaFiles { files }).run(now: Date() + 3600)
    if sweep.lost > 0 { bad.append("sweep lost \(sweep.lost)") }
    if try one("PRAGMA integrity_check") != "ok" { bad.append("integrity") }
    if try one("PRAGMA foreign_key_check") != "none" { bad.append("foreign keys") }
    for t in ["moments_fts", "transcripts_fts"] { do { try db.database.execute("INSERT INTO \(t)(\(t), rank) VALUES ('integrity-check', 1)") } catch { bad.append("\(t) index") } }
    let rows = try db.mediaFilePaths()
    let disk = Set(MediaSweep.files(under: files.folder.root).map { "media/" + $0 })
    if rows != disk { bad.append("files without rows \(disk.subtracting(rows).count), rows without files \(rows.subtracting(disk).count)") }
    let lines = (base + "\n" + log).split(separator: "\n").map(String.init)
    let deleting = lines.contains("begin delete"), deleted = lines.contains("ok delete")
    let cleaning = lines.contains("begin cleanup"), cleaned = lines.contains("ok cleanup")
    var recent: [Bool] = [], old: [Bool] = []
    for l in lines {
        let w = l.split(separator: " ").map(String.init)
        if l.hasPrefix("LOST") || l.hasPrefix("STUCK") { bad.append(l) }
        guard w.count >= 3, ["base", "recent", "last"].contains(w[0]) else { continue }
        let f = w[0] == "base" ? Array(w.dropFirst()) : w
        let there: Bool
        switch f[1] {
        case "m": there = try db.moments.rowID(for: UUID(uuidString: f[2])!) != nil
        case "t": guard let r = try db.moments.storedRow(id: UUID(uuidString: f[2])!) else { continue }; there = true; if r.moment.text.utf8.count < Int(f[3])! { bad.append("lost update") }
        default: there = rows.contains(f[2]) && (try? files.read(f[2])) != nil
        }
        switch f[0] {
        case "recent": recent.append(there); if !there && !deleting { bad.append("lost recent \(f[1])") }; if there && deleted { bad.append("still here after delete \(f[1])") }
        case "old": old.append(there); if !there && !cleaning { bad.append("lost old \(f[1])") }; if there && cleaned { bad.append("still here after cleanup \(f[1])") }
        default: if !there { bad.append("lost \(f[0]) \(f[1])") }
        }
    }
    if Set(recent).count > 1 { bad.append("half a delete") }
    if Set(old).count > 1 { bad.append("half a cleanup") }
    return bad
}
func child(_ arguments: [String], _ environment: [String: String]) throws -> (code: Int32, signal: Bool, out: String) {
    let p = Process(), pipe = Pipe()
    p.executableURL = Bundle.main.executableURL; p.arguments = arguments
    p.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
    p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
    try p.run()
    let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
    return (p.terminationStatus, p.terminationReason == .uncaughtSignal, out)
}
func every() throws {
    let shim = args[3], schema = args.contains("old-schema") ? ["old-schema"] : []
    let stride = Int(args.first { $0.hasPrefix("every=") }?.dropFirst(6) ?? "1")!
    let base = dir.appendingPathComponent("base")
    let made = try child(["prepare", base.path] + schema, [:])
    guard made.code == 0 else { fatalError("prepare \(made.out)") }
    func environment(_ root: URL, _ extra: [String: String]) -> [String: String] {
        ["DYLD_INSERT_LIBRARIES": shim, "HUNT_ROOT": root.lastPathComponent + "/"].merging(extra) { $1 }
    }
    let lock = NSLock()
    var failures: [String: [Int]] = [:], ran = 0, interrupted = 0
    func trial(_ kind: String, _ n: Int, _ extra: [String: String]) throws {
        let root = dir.appendingPathComponent("t-\(kind)-\(n)-recall-hunt-data")
        try FileManager.default.copyItem(at: base, to: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let run = try child(["script", root.path] + (kind.hasPrefix("full") && !schema.isEmpty ? ["slow-open"] : []), environment(root, extra))
        let log = root.appendingPathComponent("log.txt"), first = root.appendingPathComponent("base.txt")
        try run.out.write(to: log, atomically: true, encoding: .utf8); try made.out.write(to: first, atomically: true, encoding: .utf8)
        if !schema.isEmpty { usleep(1_100_000) }
        let seen = try child(["verify", root.path, first.path, log.path], [:])
        lock.withLock {
            ran += 1; if run.signal || run.out.contains("\n! ") || run.out.hasPrefix("! ") { interrupted += 1 }
            if seen.code != 0 { failures["\(kind): \(seen.out.replacingOccurrences(of: root.path, with: "DIR").trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)) after '\(run.out.split(separator: "\n").last ?? "")'", default: []].append(n) }
        }
    }
    let probe = dir.appendingPathComponent("count-recall-hunt-data"); try FileManager.default.copyItem(at: base, to: probe)
    let count = dir.appendingPathComponent("count.txt")
    let plain = try child(["script", probe.path], environment(probe, ["HUNT_COUNT": count.path]))
    let numbers = try String(contentsOf: count, encoding: .utf8).split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
    print("script makes \(numbers[0]) changes on disk, \(numbers[1]) of them need space; plain run exit \(plain.code)")
    var jobs: [(String, Int, [String: String])] = [("plain", 0, [:])]
    for n in Swift.stride(from: 1, through: numbers[0] + 5, by: stride) {
        jobs.append(("kill", n, ["HUNT_KILL_AT": "\(n)"])); jobs.append(("torn", n, ["HUNT_KILL_AT": "\(n)", "HUNT_TORN": "1"]))
    }
    for n in Swift.stride(from: 1, through: numbers[1] + 5, by: stride) {
        for size in [1, 3, 12, 60] { jobs.append(("full-\(size)", n, ["HUNT_FULL_AT": "\(n)", "HUNT_FULL_FOR": "\(size)"])) }
    }
    let queue = OperationQueue(); queue.maxConcurrentOperationCount = max(2, ProcessInfo.processInfo.activeProcessorCount - 1)
    for (kind, n, extra) in jobs { queue.addOperation { do { try trial(kind, n, extra) } catch { lock.withLock { failures["\(kind) harness: \(error)", default: []].append(n) } } } }
    queue.waitUntilAllOperationsAreFinished()
    print("ran \(ran), interrupted \(interrupted), bad \(failures.values.reduce(0) { $0 + $1.count })")
    for (what, at) in failures.sorted(by: { $0.value.count > $1.value.count }).prefix(25) { print("BAD x\(at.count) \(what) at \(at.sorted().prefix(12))") }
    exit(failures.isEmpty ? 0 : 3)
}

func say(_ text: String) { let d = Data((text + "\n").utf8); d.withUnsafeBytes { _ = write(1, $0.baseAddress, $0.count) } }
func stormMoment(_ at: Date, _ tag: String) -> Moment {
    let text = (0..<30).map { _ in words[Int.random(in: 0..<4000)] }.joined(separator: " ")
    return Moment(timestamp: at, appName: tag, bundleID: "test.\(tag)", windowTitle: words[Int.random(in: 0..<4000)], url: nil, text: text, source: .accessibility)
}
func storm(_ role: String) throws {
    let db = try open(), files = try EncryptedFileStore.open(in: dir, keyStore: Keys())
    let lazy = LazyMediaFiles { files }
    func loop(_ name: String, _ body: @escaping () throws -> Void) {
        Thread.detachNewThread { while true { do { try body() } catch { if !BusyRetry.isBusy(error) { say("! \(name) \(error)") } }; usleep(UInt32.random(in: 0...4000)) } }
    }
    func save(_ kind: MediaKind, deferred: Bool) throws {
        let row = try media(files, kind, Date())
        if deferred { try PendingMediaRows.keep(row, in: files) } else { do { try db.insert(row) } catch { try PendingMediaRows.keep(row, in: files) } }
        say("f \(path(row))")
    }
    for n in 0..<2 {
        loop("text\(n)") {
            var m = stormMoment(Date(), role)
            try db.moments.insert(m); say("m \(m.id)")
            let old = m; m.text += " more " + words[Int.random(in: 0..<4000)]; m.updatedAt = Date()
            if try db.moments.update(m, replacing: old) { say("t \(m.id) \(m.text.utf8.count)") }
        }
    }
    loop("video") { try save(.video, deferred: Int.random(in: 0..<4) == 0) }
    loop("audio") { try save(.audio, deferred: Int.random(in: 0..<4) == 0) }
    loop("index") {
        for p in try db.embeddings.pendingMoments(model: model, settledBefore: .distantFuture, limit: 4) {
            _ = try db.embeddings.save([ChunkVector(key: EmbeddingStore.chunkKey(model: model, text: p.moment.text), vector: [Float](repeating: 0.1, count: 384))], for: p, model: model)
        }
    }
    loop("sweep") { let r = try MediaSweep(database: db, mediaFolder: files.folder, mediaFiles: lazy).run(); if r.lost > 0 { say("LOST \(r.lost)") }; if let e = r.errors.first { say("! sweep \(e)") } }
    loop("delete") {
        let at = Date() - 40 * day + Double.random(in: 0..<20) * 60
        _ = try RecentDeleter(database: db, mediaFolder: files.folder).delete(from: at, to: at + 45)
    }
    loop("cleanup") { _ = try RetentionJob(database: db, mediaFolder: files.folder, policy: RetentionPolicy(videoDays: 39, audioDays: 39, textDays: 39, budgetBytes: 50_000_000_000)).run(); usleep(20_000) }
    loop("search") { _ = try db.moments.search(words[Int.random(in: 0..<200)], limit: 20); _ = try db.moments.moments(from: Date() - 600, to: Date()) }
    while true { sleep(60) }
}
func stormCheck(_ logs: [String]) throws -> [String] {
    var bad: [String] = []
    let db = try open(), files = try EncryptedFileStore.open(in: dir, keyStore: Keys())
    let sweep = try MediaSweep(database: db, mediaFolder: files.folder, mediaFiles: LazyMediaFiles { files }).run(now: Date() + 3600)
    if sweep.lost > 0 { bad.append("final sweep lost") }
    func one(_ sql: String) throws -> String { let s = try db.database.prepare(sql); return try s.step() ? s.string(at: 0) ?? "nil" : "none" }
    if try one("PRAGMA integrity_check") != "ok" { bad.append("integrity") }
    if try one("PRAGMA foreign_key_check") != "none" { bad.append("foreign keys") }
    for t in ["moments_fts", "transcripts_fts"] { do { try db.database.execute("INSERT INTO \(t)(\(t), rank) VALUES ('integrity-check', 1)") } catch { bad.append("\(t) index") } }
    if try one("SELECT count(*) FROM text_blocks WHERE id NOT IN (SELECT block_id FROM moment_blocks)") != "0" { bad.append("text left behind") }
    let rows = try db.mediaFilePaths(), disk = Set(MediaSweep.files(under: files.folder.root).map { "media/" + $0 })
    if !disk.subtracting(rows).isEmpty { bad.append("files without rows") }
    if !rows.subtracting(disk).isEmpty { bad.append("rows without files") }
    if try one("SELECT count(*) - count(DISTINCT file) FROM (SELECT file FROM video_segments UNION ALL SELECT file FROM audio_segments)") != "0" { bad.append("one file saved twice") }
    for log in logs {
        let whole = log.hasSuffix("\n") ? log : String(log[..<(log.lastIndex(of: "\n") ?? log.startIndex)])
        for l in whole.split(separator: "\n") {
            let w = l.split(separator: " ").map(String.init)
            if l.hasPrefix("LOST") { bad.append("a sweep reported a loss") }
            if l.hasPrefix("! ") { bad.append("error: " + l.dropFirst(2).replacingOccurrences(of: "[0-9A-F]{8}-[0-9A-F-]{27}", with: "ID", options: .regularExpression).prefix(150)) }
            guard w.count >= 2 else { continue }
            switch w[0] {
            case "m": if try db.moments.rowID(for: UUID(uuidString: w[1])!) == nil { bad.append("lost text") }
            case "t": if (try db.moments.storedRow(id: UUID(uuidString: w[1])!)?.moment.text.utf8.count ?? 0) < Int(w[2])! { bad.append("lost update") }
            case "f": if !rows.contains(w[1]) { bad.append("lost clip row") } else if (try? files.read(w[1])) == nil { bad.append("unreadable clip") }
            default: break
            }
        }
    }
    return Set(bad).sorted()
}
func storms() throws {
    let end = Date() + Double(args[3])!, lock = NSLock()
    var failures: [String: Int] = [:], ran = 0, saved = 0
    let base = dir.appendingPathComponent("base")
    guard try child(["prepare", base.path], [:]).code == 0 else { fatalError("prepare") }
    let workers = max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
    DispatchQueue.concurrentPerform(iterations: workers) { worker in
        var n = 0
        while Date() < end {
            n += 1
            let root = dir.appendingPathComponent("s-\(worker)-\(n)-recall-hunt-data")
            do {
                try FileManager.default.copyItem(at: base, to: root)
                defer { try? FileManager.default.removeItem(at: root) }
                for round in 0..<3 {
                    var running: [Process] = []
                    for role in ["app", "command"] {
                        let p = Process(), log = root.appendingPathComponent("\(role)-\(round).log")
                        FileManager.default.createFile(atPath: log.path, contents: nil)
                        p.executableURL = Bundle.main.executableURL; p.arguments = ["storm", root.path, role]
                        p.standardOutput = try FileHandle(forWritingTo: log); p.standardError = FileHandle.nullDevice
                        try p.run(); running.append(p)
                    }
                    for p in running.shuffled() { usleep(UInt32(Foundation.exp(Double.random(in: Foundation.log(20_000)...Foundation.log(4_000_000))))); kill(p.processIdentifier, SIGKILL) }
                    running.forEach { $0.waitUntilExit() }
                }
                let seen = try child(["storm-check", root.path], [:])
                lock.withLock { ran += 1; let lines = seen.out.split(separator: "\n").map(String.init); for l in lines { if l.hasPrefix("saved ") { saved += Int(l.dropFirst(6)) ?? 0 } else { failures[l, default: 0] += 1 } }; if seen.code == 2 && lines.isEmpty { failures["check crashed", default: 0] += 1 } }
            } catch { lock.withLock { failures["harness \(error)", default: 0] += 1 } }
        }
    }
    print("ran \(ran) storms of 3 rounds, 2 processes, 6 kills each; \(saved) confirmed saves checked")
    for (what, n) in failures.sorted(by: { $0.value > $1.value }).prefix(14) { print("BAD x\(n) \(what)") }
    exit(failures.isEmpty ? 0 : 3)
}

func deletes() throws {
    let db = try open(), files = try EncryptedFileStore.open(in: dir, keyStore: Keys())
    let many = Int(args[3])!
    for d in 0..<100 {
        let sample = try media(files, .audio, Date() - Double(d + 2) * day), first = files.folder.dataDirectory.appendingPathComponent(path(sample))
        try db.inTransaction {
            for n in 0..<(many / 100) {
                let name = "\(UUID().uuidString).m4a.rcl", at = Date() - Double(d + 2) * day + Double(n)
                try FileManager.default.linkItem(at: first, to: first.deletingLastPathComponent().appendingPathComponent(name))
                _ = try db.audioSegments.insert(AudioSegment(stream: .mic, file: (path(sample) as NSString).deletingLastPathComponent + "/" + name, startedAt: at, endedAt: at + 1, bytes: 40_000))
            }
        }
    }
    for gap in [0.0, 1.0, 5.0] {
        let flag = Probe()
        if gap > 0 { Thread.detachNewThread { while !flag.stop { if let row = try? media(files, Bool.random() ? .video : .audio, Date()) { _ = try? db.insert(row) }; usleep(UInt32(gap * 1_000_000 * Double.random(in: 0.5...1.5))) } } }
        let end = Date() + (gap == 5 ? 60 : 25), deleter = RecentDeleter(database: db, mediaFolder: files.folder)
        var tries = 0, failed = 0, slow = 0.0, why = ""
        while Date() < end {
            tries += 1; let t = Date()
            do { _ = try deleter.delete(from: Date() - 50 * day, to: Date() - 50 * day + 0.5) } catch { failed += 1; why = "\(error)" }
            slow = max(slow, Date().timeIntervalSince(t))
        }
        flag.stop = true; sleep(1)
        print("\(many) clips, a save every \(gap) s: \(failed) of \(tries) deletes failed, slowest \(String(format: "%.2f", slow)) s \(why.prefix(90))")
    }
}

switch command {
case "gen": try generate(days: Int(args[3])!, perDay: Int(args[4])!)
case "ops": try ops()
case "clean": try clean(textDays: Int(args[3])!)
case "prepare": try prepare()
case "script": try script()
case "verify":
    do {
        let bad = try verify(String(contentsOfFile: args[3], encoding: .utf8), String(contentsOfFile: args[4], encoding: .utf8))
        print(Set(bad).sorted().joined(separator: "; ")); exit(bad.isEmpty ? 0 : 1)
    } catch { print("could not check: \(error)"); exit(2) }
case "storm": try storm(args[3])
case "storm-check":
    do {
        let logs = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".log") }.map { try String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8) }
        let bad = try stormCheck(logs)
        print("saved \(logs.reduce(0) { $0 + $1.split(separator: "\n").filter { !$0.hasPrefix("! ") }.count })"); bad.forEach { print($0) }; exit(bad.isEmpty ? 0 : 1)
    } catch { print("could not check: \("\(error)".prefix(200))"); exit(2) }
case "storms": try storms()
case "deletes": try deletes()
case "every": try every()
case "work": try work()
case "open":
    let t = ContinuousClock.now
    do { let db = try open(); print("opened, \(try db.moments.count()) moments, \(ContinuousClock.now - t)") }
    catch { print("OPEN FAILED after \(ContinuousClock.now - t): \(error)"); exit(1) }
case "check": try check()
case "lock": try holdLock(seconds: UInt32(args[3])!, sql: args[4])
default: fatalError()
}
