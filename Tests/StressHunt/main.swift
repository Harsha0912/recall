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
    try autoreleasepool { try childInPool(arguments, environment) }
}
func childInPool(_ arguments: [String], _ environment: [String: String]) throws -> (code: Int32, signal: Bool, out: String) {
    let p = Process(), pipe = Pipe()
    p.executableURL = Bundle.main.executableURL; p.arguments = arguments
    p.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
    p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
    try p.run()
    let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
    try? pipe.fileHandleForReading.close()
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
            autoreleasepool {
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
                    running.forEach { $0.waitUntilExit(); try? ($0.standardOutput as? FileHandle)?.close() }
                }
                let seen = try child(["storm-check", root.path], [:])
                lock.withLock { ran += 1; let lines = seen.out.split(separator: "\n").map(String.init); for l in lines { if l.hasPrefix("saved ") { saved += Int(l.dropFirst(6)) ?? 0 } else { failures[l, default: 0] += 1 } }; if seen.code == 2 && lines.isEmpty { failures["check crashed", default: 0] += 1 } }
            } catch { lock.withLock { failures["harness \(error)", default: 0] += 1 } }
            }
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

struct Item: Codable { var kind: String; var id: String; var start: Double; var end: Double; var text: String; var said: Bool }
struct Manifest: Codable { var now: Double; var items: [Item] }
func when(_ t: Double) -> Date { Date(timeIntervalSince1970: t) }
func token() -> String { "tok" + UUID().uuidString.prefix(8).lowercased() }
func store(_ m: Manifest, _ path: String) throws { try JSONEncoder().encode(m).write(to: URL(fileURLWithPath: path)) }
func manifest(_ path: String) throws -> Manifest { try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: URL(fileURLWithPath: path))) }
func ack(_ item: Item) throws { say("+" + String(decoding: try JSONEncoder().encode(item), as: UTF8.self)) }
func acks(_ log: String) -> [Item] {
    let whole = log.hasSuffix("\n") ? log : String(log[..<(log.lastIndex(of: "\n") ?? log.startIndex)])
    return whole.split(separator: "\n").filter { $0.hasPrefix("+") }.compactMap { try? JSONDecoder().decode(Item.self, from: Data($0.dropFirst().utf8)) }
}
func clip(_ files: EncryptedFileStore, _ kind: MediaKind, _ start: Double, _ length: Double, bytes size: Int) throws -> MediaRow {
    let path = try files.write(Data(repeating: 9, count: size), kind: kind, startedAt: when(start), fileExtension: kind == .video ? "mp4" : "m4a")
    let bytes = try EncryptedFileStore.size(of: files.folder.url(for: path))
    if kind == .audio { return .audio(AudioSegment(stream: .mic, file: path, startedAt: when(start), endedAt: when(start + length), bytes: bytes)) }
    let frames = (0..<4).map { PendingFrame(capturedAt: when(start + Double($0) * length / 4), offsetMilliseconds: $0 * 1000) }
    return .video(VideoSegment(displayID: 1, file: path, startedAt: when(start), endedAt: when(start + length), bytes: bytes, width: 1, height: 1), frames: frames)
}
func rawMoment(_ db: Database, _ t: Double, repeated: String) throws -> Item {
    let id = UUID().uuidString, text = "\(repeated)\(token()) \(line())"
    let s = try db.prepare("INSERT INTO moments (id, timestamp, app_name, bundle_id, window_title, url, text, source) VALUES (?, ?, 'Old', 'test.old', 'Old window', NULL, ?, 'accessibility')")
    try s.bind(id, at: 1); try s.bind(when(t), at: 2); try s.bind(text, at: 3); _ = try s.step()
    return Item(kind: "m", id: id, start: t, end: t, text: text, said: false)
}
func rawDatabase() throws -> Database {
    try Database(url: dir.appendingPathComponent("recall.db"), key: Keys().readKey(named: .database)!)
}
func makeOld(_ path: String, _ version: Int) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let now = floor(Date().timeIntervalSince1970)
    var items: [Item] = []
    let files = try EncryptedFileStore.open(in: dir, keyStore: Keys())
    let db = try rawDatabase()
    try db.execute("PRAGMA journal_mode = WAL")
    try Schema.migrate(db, steps: Array(Schema.migrations.prefix(min(version, 5))))
    let shared = (0..<5).map { _ in (0..<4).map { _ in line() }.joined() }
    let many = version == 5 ? 1_200 : 150
    try db.inTransaction {
        for n in 0..<many { items.append(try rawMoment(db, now - 86_400 - Double(n) * 60, repeated: shared[n % 5])) }
        if version >= 3 {
            for n in 0..<3 {
                let t = now - 90_000 - Double(n) * 600
                if case .audio(let a) = try clip(files, .audio, t, 60, bytes: 20_000) {
                    let saved = try AudioSegmentStore(database: db).insert(a), text = token() + " " + line()
                    items.append(Item(kind: "a", id: a.file, start: t, end: t + 60, text: "", said: true))
                    _ = try TranscriptStore(database: db).insert(TranscriptRecord(audioSegmentID: saved.id, stream: .mic, startedAt: when(t), endedAt: when(t + 5), speaker: "Speaker 1", text: text))
                    items.append(Item(kind: "t", id: text, start: t, end: t + 5, text: text, said: false))
                }
                if case .video(let v, _) = try clip(files, .video, t, 60, bytes: 20_000) {
                    let saved = try VideoStore(database: db).insertSegment(v)
                    _ = try VideoStore(database: db).insertFrame(FrameRecord(capturedAt: when(t), displayID: 1, videoSegmentID: saved.id!, offsetMilliseconds: 0, momentRowID: nil))
                    items.append(Item(kind: "f", id: v.file, start: t, end: t + 60, text: "", said: false))
                }
            }
        }
        if version >= 4 {
            try db.execute("INSERT INTO moment_embeddings (moment_rowid, model, chunk, vector) SELECT rowid, 'bge-test', 0, zeroblob(64) FROM moments")
            items.append(Item(kind: "e", id: "vectors", start: 0, end: 0, text: "\(many)", said: false))
        }
    }
    if version > 5 {
        try Schema.migrate(db, steps: Array(Schema.migrations.prefix(version)))
        let moments = MomentStore(database: db)
        for n in 0..<150 {
            let t = now - 40_000 - Double(n) * 60, text = "\(shared[n % 5])\(token()) \(line())"
            let m = Moment(timestamp: when(t), appName: "Old", bundleID: "test.old", windowTitle: "Old window", url: nil, text: text, source: .accessibility)
            try moments.insert(m)
            items.append(Item(kind: "m", id: m.id.uuidString, start: t, end: t, text: text, said: false))
        }
        if version >= 9 {
            for n in 0..<5 {
                let note = token()
                try db.execute("INSERT INTO pins (time, app, title, note) VALUES (\(now - 50_000 - Double(n)), 'Old', 'Old window', '\(note)')")
                items.append(Item(kind: "p", id: note, start: now - 50_000 - Double(n), end: now - 50_000 - Double(n), text: "", said: false))
            }
        }
    }
    try store(Manifest(now: now, items: items), path)
}
func makeCurrent(_ path: String) throws {
    let now = floor(Date().timeIntervalSince1970)
    let db = try open(), files = try EncryptedFileStore.open(in: dir, keyStore: Keys())
    var items: [Item] = [], starts: [Double] = []
    for n in 0..<100 { starts.append(now - Double(n) * 110 - 5) }
    for h in stride(from: 4, to: 45 * 24, by: 5) { starts.append(now - Double(h) * 3600 - Double(Int.random(in: 0..<3000, using: &rng))) }
    try db.inTransaction {
        for (n, t) in starts.enumerated() {
            let length = [0.0, 30, 100][n % 3], text = line() + token() + " " + line()
            let m = Moment(timestamp: when(t), appName: "Now", bundleID: "test.now", windowTitle: "Window", url: nil, text: text, source: .accessibility, updatedAt: length > 0 ? when(t + length) : nil)
            try db.moments.insert(m)
            items.append(Item(kind: "m", id: m.id.uuidString, start: t, end: t + length, text: text, said: false))
            if n % 9 == 0 {
                let note = token()
                _ = try db.pins.insert(Pin(time: when(t), app: "Now", title: "Window", note: note))
                items.append(Item(kind: "p", id: note, start: t, end: t, text: "", said: false))
            }
            if n % 5 == 0 {
                let v = try clip(files, .video, t, 300, bytes: 30_000)
                try db.insert(v)
                items.append(Item(kind: "f", id: path3(v), start: t, end: t + 300, text: "", said: false))
                if case .audio(let a) = try clip(files, .audio, t + 7, 290, bytes: 30_000) {
                    let saved = try db.audioSegments.insert(a), said = n % 10 == 0
                    items.append(Item(kind: "a", id: a.file, start: t + 7, end: t + 297, text: "", said: said))
                    if said {
                        let words = token() + " " + line()
                        _ = try db.transcripts.insert(TranscriptRecord(audioSegmentID: saved.id, stream: .mic, startedAt: when(t + 9), endedAt: when(t + 20), speaker: "Speaker 1", text: words))
                        items.append(Item(kind: "t", id: words, start: t + 9, end: t + 20, text: words, said: false))
                    }
                }
            }
        }
    }
    try db.database.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    let copy = dir.appendingPathComponent("recall.db-backup-" + DatabaseUpgrade.stamp(when(now)))
    try FileManager.default.copyItem(at: dir.appendingPathComponent("recall.db"), to: copy)
    try store(Manifest(now: now, items: items), path)
}
func path3(_ row: MediaRow) -> String { path(row) }
func value(_ db: RecallDatabase, _ sql: String, _ text: String? = nil) throws -> String? {
    let s = try db.database.prepare(sql)
    if let text { try s.bind(text, at: 1) }
    return try s.step() ? s.string(at: 0) ?? "nil" : nil
}
func isHere(_ item: Item, _ db: RecallDatabase, _ rows: Set<String>, _ files: EncryptedFileStore) throws -> Bool {
    switch item.kind {
    case "m":
        guard let row = try db.moments.storedRow(id: UUID(uuidString: item.id)!) else { return false }
        if row.moment.text.trimmingCharacters(in: .whitespacesAndNewlines) != item.text.trimmingCharacters(in: .whitespacesAndNewlines) { throw CocoaError(.coderInvalidValue) }
        return true
    case "t": return try value(db, "SELECT 1 FROM transcript_segments WHERE text = ?", item.id) != nil
    case "p": return try value(db, "SELECT 1 FROM pins WHERE note = ?", item.id) != nil
    case "e": return try Int(value(db, "SELECT count(*) FROM moment_embeddings") ?? "0")! >= Int(item.text)!
    default:
        guard rows.contains(item.id) else { return false }
        _ = try files.read(item.id)
        return true
    }
}
func health(_ db: RecallDatabase, _ files: EncryptedFileStore, _ bad: inout [String]) throws -> Set<String> {
    let sweep = try MediaSweep(database: db, mediaFolder: files.folder, mediaFiles: LazyMediaFiles { files }).run(now: Date() + 3600)
    if sweep.lost > 0 { bad.append("sweep lost a clip") }
    if let e = sweep.errors.first { bad.append("sweep error \(e.prefix(60))") }
    if try value(db, "PRAGMA integrity_check") != "ok" { bad.append("integrity") }
    if try value(db, "PRAGMA foreign_key_check") != nil { bad.append("foreign keys") }
    for t in ["moments_fts", "transcripts_fts"] {
        do { try db.database.execute("INSERT INTO \(t)(\(t), rank) VALUES ('integrity-check', 1)") } catch { bad.append("\(t) index") }
    }
    let rows = try db.mediaFilePaths()
    let disk = Set(MediaSweep.files(under: files.folder.root).map { "media/" + $0 })
    if !disk.subtracting(rows).isEmpty { bad.append("files without rows") }
    if !rows.subtracting(disk).isEmpty { bad.append("rows without files") }
    return rows
}
func upgradeRun() throws {
    var held: RecallDatabase?
    for attempt in 1...300 {
        do { let db = try open(); _ = try db.scrubFreePagesOnceIfDue(); held = db; break }
        catch { say("! open \(attempt) \("\(error)".prefix(200))"); usleep(1_100_000) }
    }
    guard let db = held else { say("STUCK open"); return }
    say("opened")
    let files = try EncryptedFileStore.open(in: dir, keyStore: Keys())
    for attempt in 1...400 {
        do {
            let t = floor(Date().timeIntervalSince1970), text = token() + " " + line()
            let m = Moment(timestamp: when(t), appName: "New", bundleID: "test.new", windowTitle: "New", url: nil, text: text, source: .accessibility)
            try db.moments.insert(m)
            try ack(Item(kind: "m", id: m.id.uuidString, start: t, end: t, text: text, said: false))
            break
        } catch { say("! save \(attempt) \(error)") }
    }
    let row = try clip(files, .video, Date().timeIntervalSince1970, 5, bytes: 20_000)
    for attempt in 1...400 {
        do { try db.insert(row); try ack(Item(kind: "f", id: path(row), start: 0, end: 0, text: "", said: false)); break }
        catch { say("! clip \(attempt) \(error)") }
    }
    say("done")
}
func upgradeCheck(_ log: String, _ m: Manifest) throws -> [String] {
    var bad: [String] = []
    let db = try open(), files = try EncryptedFileStore.open(in: dir, keyStore: Keys())
    _ = try db.scrubFreePagesOnceIfDue()
    let rows = try health(db, files, &bad)
    if try db.schemaVersion() != Schema.latestVersion { bad.append("not the newest layout") }
    if log.contains("STUCK") { bad.append("stuck") }
    for (n, item) in (m.items + acks(log)).enumerated() {
        do { if try !isHere(item, db, rows, files) { bad.append("lost \(item.kind)") } } catch { bad.append("changed \(item.kind)") }
        if item.kind == "m", n % 25 == 0 {
            let word = item.text.split(whereSeparator: \.isWhitespace).first { $0.hasPrefix("tok") }
            if let word, try db.moments.search(String(word), limit: 5).count != 1 { bad.append("search misses old text") }
        }
    }
    return bad
}

enum Fate { case gone, kept, either }
struct Task3 { var from = 0.0; var to = 0.0; var policy: RetentionPolicy? }
func task(_ seed: Int, _ m: Manifest) -> Task3 {
    var g = RNG(s: UInt64(seed) &* 7919 &+ 1)
    switch seed % 4 {
    case 0: return Task3(from: m.now - Double(Int.random(in: 1...180, using: &g)) * 60, to: Date.distantFuture.timeIntervalSince1970)
    case 1:
        let back = Bool.random(using: &g) ? Int.random(in: 60...10_000, using: &g) : Int.random(in: 10_000...3_900_000, using: &g)
        let length = [1, 60, 900, 86_400, 432_000].randomElement(using: &g)!
        return Task3(from: m.now - Double(back), to: m.now - Double(back) + Double(length))
    case 2:
        let text: Int? = Bool.random(using: &g) ? Int.random(in: 1...40, using: &g) : nil
        return Task3(policy: RetentionPolicy(videoDays: Int.random(in: 1...40, using: &g), audioDays: Int.random(in: 1...40, using: &g), textDays: text))
    default:
        let budget = Int64(Int.random(in: 300_000...4_000_000, using: &g))
        return Task3(policy: RetentionPolicy(videoDays: 3650, audioDays: 3650, textDays: nil, budgetBytes: budget, deletesOldTextWhenFull: Bool.random(using: &g)))
    }
}
func fate(_ item: Item, _ t: Task3, _ now: Double) -> Fate {
    guard let policy = t.policy else {
        switch item.kind {
        case "m": return item.start < t.to && item.end >= t.from ? .gone : .kept
        case "p": return item.start >= t.from && item.start < t.to ? .gone : .kept
        default: return item.start < t.to && item.end > t.from ? .gone : .kept
        }
    }
    if policy.budgetBytes != nil {
        if item.end > now - 86_400 { return .kept }
        if ["m", "t", "p"].contains(item.kind) { return policy.deletesOldTextWhenFull ? .either : .kept }
        return item.kind == "a" && !item.said ? .kept : .either
    }
    if item.kind == "f" { return item.end < now - Double(policy.videoDays) * 86_400 ? .gone : .kept }
    if item.kind == "a" {
        let cut = now - Double(policy.audioDays) * 86_400
        if item.start >= cut { return .kept }
        return item.end < cut - 600 ? .gone : .either
    }
    guard let days = policy.textDays else { return .kept }
    let cut = now - Double(days) * 86_400
    if item.start >= cut { return .kept }
    return item.end < cut ? .gone : .either
}
func deleteRun(_ m: Manifest, _ seed: Int) throws {
    let db = try open(), files = try EncryptedFileStore.open(in: dir, keyStore: Keys())
    let t = task(seed, m)
    say("begin")
    for attempt in 1...400 {
        do {
            if let policy = t.policy {
                let r = try RetentionJob(database: db, mediaFolder: files.folder, policy: policy, mediaFiles: LazyMediaFiles { files }).run(now: when(m.now))
                let failed = !r.fileErrors.isEmpty || !(r.budget?.errors.isEmpty ?? true)
                say(failed ? "ok told" : "ok")
            } else {
                let to = t.to > m.now + 1_000_000 ? Date.distantFuture : when(t.to)
                let r = try RecentDeleter(database: db, mediaFolder: files.folder).delete(from: when(t.from), to: to)
                say(r.hasFailures ? "ok told" : "ok")
            }
            return
        } catch { say("! \(attempt) \("\(error)".prefix(200))") }
    }
    say("STUCK")
}
func deleteCheck(_ log: String, _ m: Manifest, _ seed: Int) throws -> [String] {
    var bad: [String] = []
    let db = try open(), files = try EncryptedFileStore.open(in: dir, keyStore: Keys())
    let rows = try health(db, files, &bad)
    let t = task(seed, m), lines = log.split(separator: "\n").map(String.init)
    let begun = lines.contains("begin"), done = lines.contains { $0.hasPrefix("ok") }, told = lines.contains("ok told")
    if log.contains("STUCK") { bad.append("stuck") }
    var stayed = 0, left = 0
    var keptOld = Double.infinity, goneNew = -Double.infinity
    for item in m.items {
        let here: Bool
        do { here = try isHere(item, db, rows, files) } catch { bad.append("changed \(item.kind)"); continue }
        if !here && !begun { bad.append("gone before the delete began") }
        switch fate(item, t, m.now) {
        case .kept: if !here { bad.append("deleted something not asked for: \(item.kind)") }
        case .gone:
            if here { stayed += 1 } else { left += 1 }
            if here && done { bad.append("still here after ok: \(item.kind)") }
        case .either:
            if item.kind == "f", t.policy?.budgetBytes != nil {
                if here { keptOld = min(keptOld, item.end) } else { goneNew = max(goneNew, item.end) }
            }
        }
    }
    if stayed > 0 && left > 0 { bad.append("half done") }
    if done && goneNew > keptOld { bad.append("a newer video went before an older one") }
    if t.policy == nil && left > 0 && !told {
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        if names.contains(where: { $0.hasPrefix("recall.db-backup-") || $0.hasPrefix(".retiring-") }) { bad.append("old copy left") }
    }
    return bad
}

final class Tally: @unchecked Sendable {
    let lock = NSLock()
    var ran = 0, hit = 0, skipped = 0
    var bad: [String: [String]] = [:]
    func fail(_ what: String, _ where3: String) { lock.withLock { bad[what, default: []].append(where3) } }
    func show(_ label: String) {
        print("\(label): ran \(ran), interrupted \(hit), not reached \(skipped), bad \(bad.values.reduce(0) { $0 + $1.count })")
        for (what, at) in bad.sorted(by: { $0.value.count > $1.value.count }).prefix(12) { print("BAD x\(at.count) \(what) at \(at.sorted().prefix(6))") }
    }
}
let cores = max(2, ProcessInfo.processInfo.activeProcessorCount - 1)
func trials(_ tally: Tally, _ label: String, _ base: URL, _ shim: String, script: [String], check: [String], wait: Bool, sizes: [Int], every: Int, until end: Date) throws {
    func environment(_ root: URL, _ extra: [String: String]) -> [String: String] {
        ["DYLD_INSERT_LIBRARIES": shim, "HUNT_ROOT": root.lastPathComponent + "/"].merging(extra) { $1 }
    }
    let probe = dir.appendingPathComponent("count-\(label)-recall-hunt-data"), count = dir.appendingPathComponent("count-\(label).txt")
    try FileManager.default.copyItem(at: base, to: probe)
    let plain = try child([script[0], probe.path] + script.dropFirst(), environment(probe, ["HUNT_COUNT": count.path]))
    try FileManager.default.removeItem(at: probe)
    let numbers = try String(contentsOf: count, encoding: .utf8).split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
    guard plain.code == 0, numbers.count == 2, numbers[0] > 0 else { tally.fail("plain run failed: \(plain.out.suffix(200))", label); return }
    var jobs: [(String, Int, [String: String])] = [("plain", 0, [:])]
    for n in stride(from: Int.random(in: 1...every), through: numbers[0] + 2, by: every) {
        jobs.append(("kill", n, ["HUNT_KILL_AT": "\(n)"])); jobs.append(("torn", n, ["HUNT_KILL_AT": "\(n)", "HUNT_TORN": "1"]))
    }
    for n in stride(from: Int.random(in: 1...every), through: numbers[1] + 2, by: every) {
        for size in sizes { jobs.append(("full\(size)", n, ["HUNT_FULL_AT": "\(n)", "HUNT_FULL_FOR": "\(size)"])) }
    }
    let queue = OperationQueue(); queue.maxConcurrentOperationCount = cores * (wait ? 2 : 1)
    for (kind, n, extra) in jobs.shuffled() {
        queue.addOperation {
            guard Date() < end else { tally.lock.withLock { tally.skipped += 1 }; return }
            let root = dir.appendingPathComponent("t-\(label)-\(kind)-\(n)-recall-hunt-data")
            defer { try? FileManager.default.removeItem(at: root) }
            do {
                try FileManager.default.copyItem(at: base, to: root)
                let run = try child([script[0], root.path] + script.dropFirst(), environment(root, extra))
                let log = root.appendingPathComponent("log.txt")
                try run.out.write(to: log, atomically: true, encoding: .utf8)
                if wait { usleep(1_100_000) }
                let seen = try child([check[0], root.path, log.path] + check.dropFirst(), [:])
                tally.lock.withLock { tally.ran += 1; if run.signal || run.out.contains("! ") { tally.hit += 1 } }
                if seen.code != 0 { tally.fail(String(seen.out.replacingOccurrences(of: root.path, with: "DIR").trimmingCharacters(in: .whitespacesAndNewlines).prefix(220)) + (seen.signal ? " (check crashed)" : ""), "\(label) \(kind) \(n)") }
            } catch { tally.fail("harness \("\(error)".prefix(150))", "\(label) \(kind) \(n)") }
        }
    }
    queue.waitUntilAllOperationsAreFinished()
}
func oldBase(_ version: Int) throws -> (URL, String) {
    let base = dir.appendingPathComponent("v\(version)-recall-hunt-data"), facts = dir.appendingPathComponent("v\(version).json").path
    if !FileManager.default.fileExists(atPath: facts) {
        let made = try child(["make-old", base.path, facts, "\(version)"], [:])
        guard made.code == 0 else { throw CocoaError(.fileWriteUnknown, userInfo: ["why": "make-old \(version) \(made.out.suffix(200))"]) }
    }
    return (base, facts)
}
func updates(_ shim: String, _ versions: [Int], _ seconds: Double) throws {
    let end = Date() + seconds, tally = Tally()
    for (n, version) in versions.enumerated() {
        let (base, facts) = try oldBase(version)
        let slice = end.timeIntervalSinceNow / Double(versions.count - n)
        try trials(tally, "v\(version)", base, shim, script: ["upgrade-run"], check: ["upgrade-check", facts], wait: true, sizes: [1, 4, 15], every: 1, until: Date() + slice)
    }
    tally.show("updating from layouts \(versions)")
}
func hold(_ kind: String, _ seconds: Double) throws {
    let db = try rawDatabase(), end = Date() + seconds
    if kind == "writer" {
        while Date() < end {
            do { try ack(try rawMoment(db, floor(Date().timeIntervalSince1970), repeated: "")) } catch { say("! \(error)") }
            usleep(UInt32.random(in: 0...30_000))
        }
        return
    }
    try db.execute(kind == "write" ? "BEGIN IMMEDIATE" : "BEGIN; SELECT count(*) FROM moments")
    say("held"); usleep(UInt32(seconds * 1_000_000)); try db.execute("COMMIT")
}
func busyUpdates(_ seconds: Double) throws {
    let end = Date() + seconds, tally = Tally()
    let bases = try [2, 4, 5, 6, 8, 9].map { try oldBase($0) }
    DispatchQueue.concurrentPerform(iterations: cores) { worker in
        var n = 0
        while Date() < end {
            autoreleasepool {
            n += 1
            let (base, facts) = bases.randomElement()!, kind = ["write", "read", "writer"].randomElement()!
            let root = dir.appendingPathComponent("b-\(worker)-\(n)-recall-hunt-data")
            defer { try? FileManager.default.removeItem(at: root) }
            do {
                try FileManager.default.copyItem(at: base, to: root)
                let length = exp(Double.random(in: log(0.05)...log(20))), all = root.appendingPathComponent("log.txt")
                var running: [Process] = [], logs: [URL] = []
                for (role, arguments) in [("hold", ["hold", root.path, kind, "\(length)"]), ("one", ["upgrade-run", root.path]), ("two", ["upgrade-run", root.path]), ("three", ["upgrade-run", root.path])] {
                    let p = Process(), out = root.appendingPathComponent("\(role).out")
                    FileManager.default.createFile(atPath: out.path, contents: nil)
                    p.executableURL = Bundle.main.executableURL; p.arguments = arguments
                    p.standardOutput = try FileHandle(forWritingTo: out); p.standardError = FileHandle.nullDevice
                    try p.run(); running.append(p); logs.append(out)
                    usleep(UInt32.random(in: 0...400_000))
                }
                let victims = running.dropFirst().filter { _ in Bool.random() }
                for p in victims { usleep(UInt32.random(in: 0...1_500_000)); if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
                running.forEach { $0.waitUntilExit(); try? ($0.standardOutput as? FileHandle)?.close() }
                var text = ""
                for out in logs { let part = try String(contentsOf: out, encoding: .utf8); text += part.hasSuffix("\n") || part.isEmpty ? part : part + "\n" }
                try text.write(to: all, atomically: true, encoding: .utf8)
                usleep(1_100_000)
                let seen = try child(["upgrade-check", root.path, all.path, facts], [:])
                tally.lock.withLock { tally.ran += 1; if text.contains("! ") || !victims.isEmpty { tally.hit += 1 } }
                if seen.code != 0 { tally.fail(String(seen.out.replacingOccurrences(of: root.path, with: "DIR").prefix(220)), "\(base.lastPathComponent.prefix(2)) \(kind) \(String(format: "%.1f", length))s") }
            } catch { tally.fail("harness \("\(error)".prefix(150))", "\(worker)-\(n)") }
            }
        }
    }
    tally.show("updating while busy")
}
func deletions(_ shim: String, _ seconds: Double) throws {
    let end = Date() + seconds, tally = Tally()
    let base = dir.appendingPathComponent("now-recall-hunt-data"), facts = dir.appendingPathComponent("now.json").path
    let made = try child(["make-current", base.path, facts], [:])
    guard made.code == 0 else { print("BAD make-current \(made.out.suffix(300))"); return }
    var seed = args.count > 5 ? Int(args[5])! : Int.random(in: 0..<100_000) * 4
    let first = seed
    while Date() < end {
        try trials(tally, "s\(seed)", base, shim, script: ["delete-run", facts, "\(seed)"], check: ["delete-check", facts, "\(seed)"], wait: false, sizes: [1, 5, 40], every: Int.random(in: 3...11), until: end)
        seed += 1
    }
    tally.show("\(seed - first) different deletes and cleanups")
}

func probeDamage(_ m: Manifest) throws {
    var held: RecallDatabase?
    func attempt(_ name: String, _ body: () throws -> Bool) { do { say("\(name) \(try body() ? "ok" : "wrong")") } catch { say("\(name) failed \("\(error)".prefix(120))") } }
    attempt("open") { held = try open(); return true }
    guard let db = held else { return }
    let files = try EncryptedFileStore.open(in: dir, keyStore: Keys())
    attempt("save-text") { try db.moments.insert(Moment(timestamp: Date(), appName: "New", bundleID: "test.new", windowTitle: "New", url: nil, text: token() + " " + line(), source: .accessibility)); return true }
    attempt("save-clip") { try db.insert(try clip(files, .video, Date().timeIntervalSince1970, 5, bytes: 5_000)); return true }
    attempt("save-speech") { _ = try db.transcripts.insert(TranscriptRecord(audioSegmentID: nil, stream: .mic, startedAt: Date(), endedAt: Date() + 2, speaker: nil, text: line())); return true }
    attempt("search") { _ = try db.moments.search(words[0], limit: 20); return true }
    attempt("last-hour") { try db.moments.moments(from: when(m.now - 3600), to: Date() + 60).count >= 30 }
    var unread = 0
    let rows = (try? db.mediaFilePaths()) ?? []
    for item in m.items { if (try? isHere(item, db, rows, files)) != true { unread += 1 } }
    say("unread \(unread) of \(m.items.count)")
    attempt("delete") { _ = try RecentDeleter(database: db, mediaFolder: files.folder).deleteLast(minutes: 10); return true }
    attempt("cleanup") { _ = try RetentionJob(database: db, mediaFolder: files.folder, policy: RetentionPolicy(videoDays: 20, audioDays: 20, textDays: 20)).run(); return true }
}
func pageNames() throws {
    let db = try open(), s = try db.database.prepare("SELECT pageno, name FROM dbstat")
    while try s.step() { print("\(s.int(at: 0)) \(s.string(at: 1) ?? "?")") }
}
func harm(_ url: URL, _ kind: String, at offset: UInt64, length: Int) throws {
    let h = try FileHandle(forUpdating: url); defer { try? h.close() }
    if kind == "cut" { try h.truncate(atOffset: offset); return }
    try h.seek(toOffset: offset)
    let old = try h.read(upToCount: length) ?? Data()
    try h.seek(toOffset: offset)
    switch kind {
    case "zero": try h.write(contentsOf: Data(count: old.count))
    case "half": try h.write(contentsOf: Data((0..<(old.count / 2)).map { _ in UInt8.random(in: 0...255) }))
    default: if let first = old.first { try h.write(contentsOf: Data([first ^ 0x55])) }
    }
}
final class Counts: @unchecked Sendable {
    var lost: [String: Int] = [:], walRuns = 0
    var runs: [String: Int] = [:], failures: [String: [String: Int]] = [:], messages: [String: Int] = [:]
}
func damages(_ seconds: Double) throws {
    let c = Counts()
    let base = dir.appendingPathComponent("now-recall-hunt-data"), facts = dir.appendingPathComponent("now.json").path
    let made = try child(["make-current", base.path, facts], [:])
    guard made.code == 0 else { print("BAD make-current \(made.out.suffix(300))"); return }
    for l in try child(["clip-damage", base.path + "-clips", base.path, facts], [:]).out.split(separator: "\n") { print("clips: \(l)") }
    var names: [Int: String] = [:]
    for l in try child(["pages", base.path], [:]).out.split(separator: "\n") { let w = l.split(separator: " "); if w.count == 2, let n = Int(w[0]) { names[n] = String(w[1]) } }
    let file = "recall.db", size = try EncryptedFileStore.size(of: base.appendingPathComponent(file)), pages = size / 4096
    print("\(pages) pages, \(names.count) named")
    let lock = NSLock(), walEnd = Date() + seconds * 0.35
    DispatchQueue.concurrentPerform(iterations: cores) { worker in
        var n = 0
        while Date() < walEnd {
            autoreleasepool {
            n += 1
            let root = dir.appendingPathComponent("w-\(worker)-\(n)-recall-hunt-data")
            defer { try? FileManager.default.removeItem(at: root) }
            var line3 = ""
            do {
                try FileManager.default.copyItem(at: base, to: root)
                let run = try child(["wal-writer", root.path, "\(Int.random(in: 2...90))"], [:]), log = root.appendingPathComponent("log.txt")
                try run.out.write(to: log, atomically: true, encoding: .utf8)
                let wal = root.appendingPathComponent("recall.db-wal"), bytes = try EncryptedFileStore.size(of: wal)
                let kind = ["cut", "flip", "half", "none"].randomElement()!
                if bytes > 100, kind != "none" { try harm(wal, kind, at: UInt64(Int.random(in: 32..<bytes)), length: 2048) }
                let seen = try child(["wal-check", root.path, log.path], [:])
                line3 = "\(kind): \(seen.out.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))"
            } catch { line3 = "harness \("\(error)".prefix(150))" }
            lock.withLock { c.walRuns += 1; c.lost[line3, default: 0] += 1 }
            }
        }
    }
    print("journal damage: \(c.walRuns) runs")
    for (what, n) in c.lost.sorted(by: { $0.value > $1.value }).prefix(9) { print("journal x\(n) \(what)") }
    var jobs: [(Int, String)] = []
    for p in 1...pages { for kind in ["flip", "zero", "half", "cut"] { jobs.append((p, kind)) } }
    let named = names
    let end = Date() + seconds * 0.6, queue = OperationQueue(); queue.maxConcurrentOperationCount = cores
    for (p, kind) in jobs.shuffled() {
        queue.addOperation {
            guard Date() < end else { return }
            let root = dir.appendingPathComponent("d-\(p)-\(kind)-recall-hunt-data")
            defer { try? FileManager.default.removeItem(at: root) }
            guard (try? FileManager.default.copyItem(at: base, to: root)) != nil,
                (try? harm(root.appendingPathComponent(file), kind, at: UInt64(p - 1) * 4096, length: 4096)) != nil,
                let seen = try? child(["probe-damage", root.path, facts], [:]) else { return }
            let name = kind == "cut" ? "(file cut short)" : named[p] ?? "page"
            lock.withLock {
                c.runs[name, default: 0] += 1
                if seen.signal { c.failures[name, default: [:]]["crashed", default: 0] += 1 }
                for l in seen.out.split(separator: "\n") {
                    let w = l.split(separator: " ", maxSplits: 2).map(String.init)
                    if w.count > 1, w[1] == "failed" || w[1] == "wrong" { c.failures[name, default: [:]][w[0], default: 0] += 1; if w.count > 2 { c.messages[w[0] + ": " + w[2], default: 0] += 1 } }
                    if w[0] == "unread", w.count > 1, Int(w[1]) ?? 0 > 0 { c.failures[name, default: [:]]["some-unread", default: 0] += 1 }
                }
            }
        }
    }
    queue.waitUntilAllOperationsAreFinished()
    for (name, n) in c.runs.sorted(by: { $0.value > $1.value }).prefix(16) {
        let f = (c.failures[name] ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        print("page \(name) x\(n): \(f)")
    }
    for (what, n) in c.messages.sorted(by: { $0.value > $1.value }).prefix(5) { print("message x\(n) \(what)") }
}
func walWriter(_ many: Int) throws {
    let db = try open(), files = try EncryptedFileStore.open(in: dir, keyStore: Keys())
    for n in 0..<many {
        let t = Date().timeIntervalSince1970, text = token() + " " + line()
        let m = Moment(timestamp: Date(), appName: "New", bundleID: "test.new", windowTitle: "New", url: nil, text: text, source: .accessibility)
        try db.moments.insert(m); try ack(Item(kind: "m", id: m.id.uuidString, start: t, end: t, text: text, said: false))
        if n % 3 == 0 { let row = try clip(files, .video, t, 5, bytes: 5_000); try db.insert(row); try ack(Item(kind: "f", id: path(row), start: t, end: t, text: "", said: false)) }
    }
    kill(getpid(), SIGKILL)
}
func walCheck(_ log: String) throws {
    let db = try open(), files = try EncryptedFileStore.open(in: dir, keyStore: Keys())
    let saved = acks(log), before = Set(MediaSweep.files(under: files.folder.root))
    let sweep = try MediaSweep(database: db, mediaFolder: files.folder, mediaFiles: LazyMediaFiles { files }).run(now: Date() + 3600)
    let rows = try db.mediaFilePaths()
    var texts = 0, clips = 0
    for item in saved { if (try? isHere(item, db, rows, files)) != true { if item.kind == "m" { texts += 1 } else { clips += 1 } } }
    let gone = before.subtracting(MediaSweep.files(under: files.folder.root)).count
    let ok = try value(db, "PRAGMA integrity_check") == "ok"
    let told = MediaLossLog(dataDirectory: dir).entries().count
    print("texts lost \(texts > 0), clips lost \(clips > 0), good clip files then deleted \(gone > 0), told \(told > 0 || sweep.lost > 0), database \(ok ? "sound" : "damaged")")
}
func clipDamage(_ source: String, _ m: Manifest) throws {
    try FileManager.default.copyItem(atPath: source, toPath: dir.path)
    let db = try open(), files = try EncryptedFileStore.open(in: dir, keyStore: Keys()), now = m.now
    var picked: Set<String> = [], cases: [(String, String)] = []
    for kind in ["f", "a"] {
        for recent in [true, false] {
            for how in ["flip", "cut", "empty", "missing"] {
                guard let item = m.items.first(where: { $0.kind == kind && !picked.contains($0.id) && (recent ? $0.end > now - 86_400 : $0.end < now - 10 * 86_400) }) else { continue }
                picked.insert(item.id)
                let url = try files.folder.url(for: item.id), size = try EncryptedFileStore.size(of: url)
                switch how {
                case "flip": try harm(url, "flip", at: UInt64(size / 2), length: 1)
                case "cut": try harm(url, "cut", at: UInt64(size / 2), length: 0)
                case "empty": try harm(url, "cut", at: 0, length: 0)
                default: try FileManager.default.removeItem(at: url)
                }
                cases.append(("\(kind == "f" ? "video" : "audio") \(recent ? "today" : "older") \(how)", item.id))
            }
        }
    }
    for how in ["flip", "cut", "empty", "none"] {
        let row = try clip(files, .video, now, 5, bytes: 5_000)
        try PendingMediaRows.keep(row, in: files)
        let side = try files.folder.url(for: PendingMediaRows.sidecarPath(for: path(row))), size = try EncryptedFileStore.size(of: side)
        if how == "flip" { try harm(side, "flip", at: UInt64(size / 2), length: 1) }
        if how == "cut" { try harm(side, "cut", at: UInt64(size / 2), length: 0) }
        if how == "empty" { try harm(side, "cut", at: 0, length: 0) }
        cases.append(("waiting clip, its note \(how)", path(row)))
        picked.insert(path(row))
    }
    let sweep = try MediaSweep(database: db, mediaFolder: files.folder, mediaFiles: LazyMediaFiles { files }).run(now: Date() + 3600)
    let rows = try db.mediaFilePaths()
    var groups: [String: [String]] = [:]
    for (name, file) in cases {
        let there = FileManager.default.fileExists(atPath: try files.folder.url(for: file).path)
        groups["row \(rows.contains(file) ? "kept" : "gone"), file \(there ? "kept" : "gone")", default: []].append(name)
    }
    for (what, which) in groups.sorted(by: { $0.key < $1.key }) { print("\(what): \(which.joined(separator: "; "))") }
    var others = 0
    for item in m.items where !picked.contains(item.id) { if (try? isHere(item, db, rows, files)) != true { others += 1 } }
    print("others hurt \(others), sweep recovered \(sweep.recovered) lost \(sweep.lost) errors \(sweep.errors.count), log says \(MediaLossLog(dataDirectory: dir).entries().count)")
}
func answer(_ body: () throws -> [String]) {
    do { let bad = try body(); print(Set(bad).sorted().joined(separator: "; ")); exit(bad.isEmpty ? 0 : 1) } catch { print("could not check: \("\(error)".prefix(200))"); exit(2) }
}
func text(_ path: String) throws -> String { try String(contentsOfFile: path, encoding: .utf8) }

let plainMarker = "plainmarkerzz"
func footprint() -> (now: Int, peak: Int) {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let size = Int(count)
    let code = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: size) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    guard code == KERN_SUCCESS else { return (0, 0) }
    return (Int(info.phys_footprint) / 1_000_000, Int(info.ledger_phys_footprint_peak) / 1_000_000)
}
func vacMake(_ days: Int, _ perDay: Int) throws {
    let started = Date()
    try generate(days: days, perDay: perDay)
    let db = try open()
    try db.inTransaction {
        for n in 0..<2_000 {
            let text = "\(plainMarker) kept \(n) " + (0..<6).map { _ in line() }.joined()
            try db.moments.insert(Moment(timestamp: Date() - Double(n) * 60, appName: "Now", bundleID: "test.now", windowTitle: "\(plainMarker) title", url: nil, text: text, source: .accessibility))
        }
    }
    try db.database.execute("PRAGMA secure_delete = OFF")
    _ = try db.moments.delete(from: .distantPast, to: Date() - Double(days) * day * 0.9)
    try db.database.execute("DROP TABLE free_pages_scrubbed")
    try db.database.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    print("made \(size()) with \(try db.moments.count()) moments, \(try value(db, "PRAGMA freelist_count") ?? "?") free pages, in \(Int(Date().timeIntervalSince(started))) s")
}
func vacRun(_ variant: String) throws {
    let db = try open()
    if variant == "options" {
        let s = try db.database.prepare("PRAGMA compile_options")
        var kept: [String] = []
        while try s.step() { if let o = s.string(at: 0), o.contains("TEMP") || o.contains("CACHE") || o.contains("CODEC") || o.contains("MMAP") { kept.append(o) } }
        print("options \(kept.joined(separator: " ")), sqlcipher \(try value(db, "PRAGMA cipher_version") ?? "?"), temp_store \(try value(db, "PRAGMA temp_store") ?? "?"), cache_size \(try value(db, "PRAGMA cache_size") ?? "?")")
        return
    }
    if variant == "control" {
        try db.database.execute("PRAGMA temp_store = FILE")
        let s = try db.database.prepare("SELECT text, id FROM moment_texts JOIN moments ON moments.rowid = moment_rowid ORDER BY text DESC")
        var rows = 0
        while try s.step() { rows += 1 }
        print("control sorted \(rows) rows")
        return
    }
    if variant != "memory" { try db.database.execute("PRAGMA temp_store = FILE") }
    let probe = Probe(), done = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        while !probe.stop {
            probe.note("save") { try db.moments.insert(Moment(timestamp: Date(), appName: "Live", bundleID: "live", windowTitle: "t", url: nil, text: "live \(UUID())", source: .accessibility)) }
            usleep(100_000)
        }
        done.signal()
    }
    usleep(300_000)
    let before = footprint(), t = Date()
    let result = try db.scrubFreePagesOnceIfDue()
    let took = Date().timeIntervalSince(t), after = footprint()
    probe.stop = true
    done.wait()
    print("\(variant) \(result): extra memory \(after.peak - before.now) MB, \(String(format: "%.1f", took)) s, longest save \(String(format: "%.1f", (probe.worst["save"] ?? 0) / 1000)) s, save errors \(probe.errors.values.reduce(0, +)), now \(size())")
}
func vacCheck() throws {
    let db = try open()
    let sound = try value(db, "PRAGMA integrity_check") == "ok"
    let links = try value(db, "PRAGMA foreign_key_check") == nil
    let marked = try db.moments.search(plainMarker, limit: 5_000).count
    print("check: \(sound && links ? "sound" : "DAMAGED"), marked rows found \(marked), free pages \(try value(db, "PRAGMA freelist_count") ?? "?"), again \(try db.scrubFreePagesOnceIfDue())")
}
func vacSeries(_ audit: String, _ days: Int, _ perDay: Int) throws {
    let base = dir.appendingPathComponent("base-recall-hunt-data")
    func free() -> Int { Int((DatabaseUpgrade.availableBytes(in: dir) ?? 0) / 1_000_000_000) }
    print("Mac with \(ProcessInfo.processInfo.physicalMemory / 1_000_000_000) GB memory, \(ProcessInfo.processInfo.activeProcessorCount) cores, \(free()) GB free")
    let made = try child(["vac-make", base.path, "\(days)", "\(perDay)"], [:])
    print(made.out.split(separator: "\n").suffix(1).joined())
    guard made.code == 0 else { print("BAD make \(made.code)"); return }
    print(try child(["vac-run", base.path, "options"], [:]).out.trimmingCharacters(in: .newlines))
    func once(_ variant: String, _ label: String, check: Bool, audited: Bool) throws {
        let root = dir.appendingPathComponent("run-recall-hunt-data"), report = dir.appendingPathComponent("audit.txt")
        try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: report)
        try FileManager.default.copyItem(at: base, to: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let run = try child(["vac-run", root.path, variant], audited ? ["DYLD_INSERT_LIBRARIES": audit, "HUNT_ROOT": root.lastPathComponent + "/", "HUNT_AUDIT": report.path] : [:])
        print("\(label) \(run.out.trimmingCharacters(in: .newlines))\(run.signal ? " KILLED by signal \(run.code)" : run.code == 0 ? "" : " exit \(run.code)")")
        if audited { print("  written: \(((try? String(contentsOf: report, encoding: .utf8)) ?? "no report").trimmingCharacters(in: .newlines))") }
        if check { print("  \(try child(["vac-check", root.path], [:]).out.trimmingCharacters(in: .newlines))") }
    }
    for n in 1...3 {
        for variant in n % 2 == 1 ? ["memory", "file"] : ["file", "memory"] { try once(variant, "run \(n)", check: n == 1, audited: false) }
    }
    try once("control", "audit", check: false, audited: true)
    try once("file", "audit", check: true, audited: true)
    try once("memory", "audit", check: false, audited: true)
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
case "make-old": try makeOld(args[3], Int(args[4])!)
case "make-current": try makeCurrent(args[3])
case "upgrade-run": try upgradeRun()
case "upgrade-check": answer { try upgradeCheck(try text(args[3]), try manifest(args[4])) }
case "delete-run": try deleteRun(try manifest(args[3]), Int(args[4])!)
case "delete-check": answer { try deleteCheck(try text(args[3]), try manifest(args[4]), Int(args[5])!) }
case "hold": try hold(args[3], Double(args[4])!)
case "probe-damage": try probeDamage(try manifest(args[3]))
case "pages": try pageNames()
case "wal-writer": try walWriter(Int(args[3])!)
case "wal-check": try walCheck(try text(args[3]))
case "clip-damage": try clipDamage(args[3], try manifest(args[4]))
case "r3-update": try updates(args[3], args[5].split(separator: ",").map { Int($0)! }, Double(args[4])!)
case "r3-busy": try busyUpdates(Double(args[4])!)
case "r3-delete": try deletions(args[3], Double(args[4])!)
case "r3-damage": try damages(Double(args[4])!)
case "vac-make": try vacMake(Int(args[3])!, Int(args[4])!)
case "vac-run": try vacRun(args[3])
case "vac-check": try vacCheck()
case "vac": try vacSeries(args[3], Int(args[4])!, Int(args[5])!)
default: fatalError()
}
