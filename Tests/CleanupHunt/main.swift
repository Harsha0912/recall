import Darwin
import Foundation
import RecallCore
import CommonCrypto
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
let keptMarker = "plainmarkerzz", deletedMarker = "goneforeverqq"
let acks = dir.appendingPathComponent("acks.txt")
func value(_ db: RecallDatabase, _ sql: String) throws -> String? {
    let s = try db.database.prepare(sql)
    return try s.step() ? s.string(at: 0) ?? "nil" : nil
}
func number(_ db: RecallDatabase, _ sql: String) throws -> Int { Int(try value(db, sql) ?? "0") ?? 0 }
func bytes(_ path: String) -> Int {
    ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.intValue ?? 0
}
func freeBytes(_ path: String) -> Int {
    var s = statfs()
    return statfs(path, &s) == 0 ? Int(s.f_bavail) * Int(s.f_bsize) : 0
}
func swapUsed() -> Int {
    var u = xsw_usage(), n = MemoryLayout<xsw_usage>.size
    return sysctlbyname("vm.swapusage", &u, &n, nil, 0) == 0 ? Int(u.xsu_used) / 1_000_000 : -1
}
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
func make(_ days: Int, _ perDay: Int) throws {
    let started = Date()
    try generate(days: days, perDay: perDay)
    let db = try open(), old = Date() - Double(days) * day
    if let extra = Int(ProcessInfo.processInfo.environment["HUNT_TOPUP"] ?? ""), extra > 0 {
        try db.database.execute("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < \(extra * 1_000_000 / 850)) INSERT INTO embedding_vectors (chunk_key, vector) SELECT CAST(printf('top%013d', i) AS BLOB), randomblob(768) FROM n")
        print("topped up to \(size()) after \(Int(Date().timeIntervalSince(started))) s")
    }
    try db.inTransaction {
        for n in 0..<2_000 {
            let kept = "\(keptMarker) kept \(n) " + (0..<6).map { _ in line() }.joined()
            try db.moments.insert(Moment(timestamp: Date() - Double(n) * 60, appName: "Now", bundleID: "test.now", windowTitle: "title", url: nil, text: kept, source: .accessibility))
            let gone = "\(deletedMarker) \(n) " + (0..<6).map { _ in line() }.joined()
            try db.moments.insert(Moment(timestamp: old + Double(n), appName: "Old", bundleID: "test.old", windowTitle: "title", url: nil, text: gone, source: .accessibility))
        }
    }
    try db.database.execute("PRAGMA secure_delete = OFF")
    _ = try db.moments.delete(from: .distantPast, to: Date() - Double(days) * day * (days > 1_000 ? 0.99 : 0.9))
    _ = try db.purgeDeletedContent()
    try db.database.execute("DROP TABLE free_pages_scrubbed")
    try db.database.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    print("made \(size()), \(try db.moments.count()) moments, \(try number(db, "PRAGMA freelist_count")) free pages, \(Int(Date().timeIntervalSince(started))) s")
}
func oldScrub(_ db: RecallDatabase, _ anySpace: Bool) throws -> String {
    try db.database.locked {
        if try Schema.hasScrubbedFreePages(db.database) { return "alreadyDone" }
        let needed = try 2 * number(db, "PRAGMA page_count") * number(db, "PRAGMA page_size")
        let available = anySpace ? Int.max : Int(DatabaseUpgrade.availableBytes(in: dir) ?? 0)
        guard available >= needed else { return "notEnoughSpace" }
        try db.database.execute("VACUUM")
        try Schema.markFreePagesScrubbed(db.database)
        let s = try db.database.prepare("PRAGMA wal_checkpoint(TRUNCATE)")
        return try s.step() && s.int(at: 0) != 0 ? "done, busy" : "done"
    }
}
func run(_ variant: String, _ anySpace: Bool) throws {
    let db = try open(), other = try open(), probe = Probe(), group = DispatchGroup()
    FileManager.default.createFile(atPath: acks.path, contents: nil)
    let log = try FileHandle(forWritingTo: acks)
    func loop(_ work: @escaping () -> Void) {
        group.enter()
        Thread.detachNewThread { while !probe.stop { autoreleasepool { work() }; usleep(100_000) }; group.leave() }
    }
    func live() -> Moment { Moment(timestamp: Date(), appName: "Live", bundleID: "live", windowTitle: "t", url: nil, text: "live \(UUID())", source: .accessibility) }
    let start = freeBytes(dir.path)
    var least = start
    loop { least = min(least, freeBytes(dir.path)) }
    loop { probe.note("save") { let m = live(); try db.moments.insert(m); try log.write(contentsOf: Data("\(m.id.uuidString)\n".utf8)) } }
    loop { probe.note("read") { _ = try db.moments.newestMoments(since: Date() - 60, limit: 5) } }
    loop { probe.note("otherRead") { _ = try other.moments.newestMoments(since: Date() - 60, limit: 5) } }
    loop { probe.note("otherSave") { let m = live(); try other.moments.insert(m); try log.write(contentsOf: Data("\(m.id.uuidString)\n".utf8)) } }
    usleep(500_000)
    let before = footprint(), swap = swapUsed(), t = Date()
    var result = ""
    do {
        if variant == "old" {
            result = try oldScrub(db, anySpace)
        } else {
            var said = anySpace ? try db.scrubFreePagesOnceIfDue(availableBytes: { _ in .max / 4 }) : try db.scrubFreePagesOnceIfDue()
            result = "\(said)"
            while said == .waitingForReaders {
                sleep(1)
                said = try db.scrubFreePagesOnceIfDue(rewritten: true)
                result += ", \(said)"
            }
        }
    } catch { result = "FAILED \(error)" }
    let took = Date().timeIntervalSince(t), after = footprint()
    usleep(300_000)
    probe.stop = true
    group.wait()
    let waits = ["save", "read", "otherRead", "otherSave"].map { "\($0) \(String(format: "%.1f", (probe.worst[$0] ?? 0) / 1000))" }.joined(separator: " ")
    print("\(result) | extra memory \(after.peak - before.now) MB | \(String(format: "%.1f", took)) s | longest waits s: \(waits) | extra disk \((start - least) / 1_000_000) MB | swap \(swap)->\(swapUsed()) MB | now \(size()) | errors \(probe.errors)")
}
func scan() throws -> (Int, Int) {
    let key = try Keys().readKey(named: .database)!, needle = Array(deletedMarker.utf8)
    func count(_ path: String, _ header: Int, _ frame: Int, wal: Bool) throws -> Int {
        guard let file = FileHandle(forReadingAtPath: path) else { return 0 }
        try file.seek(toOffset: UInt64(header))
        var hits = 0, index = 0, more = true
        while more {
            try autoreleasepool {
                let chunk = [UInt8](try file.read(upToCount: (frame + 4096) * 4096) ?? Data())
                if chunk.isEmpty { more = false; return }
                var at = 0, out = [UInt8](repeating: 0, count: 4096)
                while at + frame + 4096 <= chunk.count {
                    let first = wal ? chunk[at..<at + 4].reduce(0) { $0 << 8 | Int($1) } == 1 : index == 0
                    let skip = first ? 16 : 0
                    var moved = 0
                    chunk.withUnsafeBytes { raw in
                        let page = raw.baseAddress! + at + frame
                        _ = key.withUnsafeBytes { CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), 0, $0.baseAddress!, 32, page + 4016, page + skip, 4016 - skip, &out, 4096, &moved) }
                    }
                    if memmem(out, moved, needle, needle.count) != nil { hits += 1 }
                    at += frame + 4096
                    index += 1
                }
            }
        }
        return hits
    }
    let main = dir.appendingPathComponent("recall.db").path
    return (try count(main, 0, 0, wal: false), try count(main + "-wal", 32, 24, wal: true))
}
func check() throws {
    let left = "journal \(bytes(dir.path + "/recall.db-wal") / 1_000_000) MB before opening"
    let db = try open()
    let sound = try value(db, "PRAGMA integrity_check") == "ok" && value(db, "PRAGMA foreign_key_check") == nil
    let fts = (try? db.database.execute("INSERT INTO moments_fts(moments_fts) VALUES ('integrity-check')")) != nil
    let kept = try db.moments.search(keptMarker, limit: 5_000).count
    let ids = ((try? String(contentsOf: acks, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { UUID(uuidString: String($0)) }
    let lost = try ids.filter { try db.moments.storedRow(id: $0) == nil }.count
    let marked = try number(db, "SELECT count(*) FROM sqlite_master WHERE name = 'free_pages_scrubbed'") > 0
        ? try number(db, "SELECT count(*) FROM free_pages_scrubbed") : 0
    let found = try scan()
    print("\(sound && fts ? "sound" : "DAMAGED"), kept rows \(kept) of 2000, saves lost \(lost) of \(ids.count), marked done \(marked > 0), pages with deleted words \(found.0) in the file and \(found.1) in the journal, \(left), \(try number(db, "PRAGMA freelist_count")) free pages")
}
func control() throws {
    let db = try open()
    try db.database.execute("PRAGMA temp_store = FILE")
    let s = try db.database.prepare("SELECT text, moment_rowid FROM moment_texts ORDER BY text DESC")
    var rows = 0
    while try s.step() { rows += 1 }
    print("sorted \(rows) rows")
}
func hog(_ gigabytes: Double) {
    let n = Int(gigabytes * 1_000_000_000), p = mmap(nil, n, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0)!
    arc4random_buf(p, n)
    print("ready")
    while true { var at = 0; while at < n { p.advanced(by: at).assumingMemoryBound(to: UInt8.self).pointee &+= 1; at += 16_384 }; usleep(200_000) }
}
func child(_ arguments: [String], _ environment: [String: String] = [:]) throws -> String {
    let p = Process(), pipe = Pipe()
    p.executableURL = Bundle.main.executableURL
    p.arguments = arguments
    p.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
    p.standardOutput = pipe
    p.standardError = pipe
    try p.run()
    let pid = p.processIdentifier, stuck = DispatchWorkItem { kill(pid, SIGKILL) }
    DispatchQueue.global().asyncAfter(deadline: .now() + 1_800, execute: stuck)
    let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .newlines)
    p.waitUntilExit()
    stuck.cancel()
    try? pipe.fileHandleForReading.close()
    return out + (p.terminationReason == .uncaughtSignal ? " KILLED by signal \(p.terminationStatus)" : p.terminationStatus == 0 ? "" : " exit \(p.terminationStatus)")
}
func tool(_ path: String, _ arguments: [String]) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = arguments
    p.standardOutput = FileHandle.nullDevice
    try p.run()
    p.waitUntilExit()
    if p.terminationStatus != 0 { print("BAD \(path) \(arguments) exit \(p.terminationStatus)") }
}
let base = dir.appendingPathComponent("base-recall-hunt-data")
func fresh(_ name: String) throws -> URL {
    let root = dir.appendingPathComponent("\(name)-recall-hunt-data")
    try? FileManager.default.removeItem(at: root)
    try tool("/bin/cp", ["-R", base.path, root.path])
    return root
}
func drop(_ root: URL) { try? FileManager.default.removeItem(at: root) }
func prepare(_ days: Int, topUp: Int = 0) throws {
    drop(base)
    print("== \(days) days, \(ProcessInfo.processInfo.physicalMemory / 1_000_000_000) GB memory, \(freeBytes(dir.path) / 1_000_000_000) GB free disk")
    print(try child(["make", base.path, "\(days)", "1100"], ["HUNT_TOPUP": "\(topUp)"]).split(separator: "\n").last.map { String($0) } ?? "nothing made")
    print("start: \(try child(["check", base.path]))")
}
func series(_ days: Int, _ runs: Int, _ topUp: Int) throws {
    try prepare(days, topUp: topUp)
    let order = [["old", "new", "same"], ["new", "same", "old"], ["same", "old", "new"]]
    for n in 0..<runs {
        for label in order[n % 3] {
            let root = try fresh("run")
            print("\(days) run \(n + 1) \(label): \(try child(["run", root.path, label == "same" ? "old" : label]))")
            if n == 0 { print("  \(try child(["check", root.path]))") }
            drop(root)
        }
    }
}
func audits(_ shim: String, _ days: Int) throws {
    try prepare(days)
    for name in ["control", "old", "new"] {
        let root = try fresh("audit"), report = dir.appendingPathComponent("audit.txt")
        drop(report)
        print("audit \(name): \(try child(name == "control" ? ["control", root.path] : ["run", root.path, name], ["DYLD_INSERT_LIBRARIES": shim, "HUNT_ROOT": root.lastPathComponent + "/", "HUNT_AUDIT": report.path]))")
        print("  \((try? String(contentsOf: report, encoding: .utf8)) ?? "no report")")
        drop(root)
    }
}
func kills(_ shim: String, _ days: Int, _ only: String, _ part: Int) throws {
    try prepare(days)
    let whole = Double(bytes(base.path + "/recall.db"))
    for (variant, points) in [("old", stride(from: 0.1, to: 2.0, by: 0.3)), ("new", stride(from: 0.1, to: 3.0, by: 0.2))] {
        for (index, point) in points.enumerated() where variant == only && index % 2 == part {
            let root = try fresh("kill"), name = "\(variant) stopped after \(String(format: "%.1f", point))x written"
            print("\(name): \(try child(["run", root.path, variant], ["DYLD_INSERT_LIBRARIES": shim, "HUNT_ROOT": root.lastPathComponent + "/", "HUNT_KILL": "\(Int(point * whole))"]))")
            print("  after: \(try child(["check", root.path]))")
            print("  next start: \(try child(["run", root.path, variant]))")
            print("  then: \(try child(["check", root.path]))")
            drop(root)
        }
    }
}
func full(_ days: Int, _ only: String) throws {
    try prepare(days)
    let whole = bytes(base.path + "/recall.db"), image = dir.appendingPathComponent("small.dmg").path
    let mount = dir.appendingPathComponent("disk-recall-hunt-data").path
    for variant in [only] {
        for room in [0.05, 0.5, 0.9, 1.3, 1.7, 1.95] {
            try? FileManager.default.createDirectory(atPath: mount, withIntermediateDirectories: true)
            try tool("/usr/bin/hdiutil", ["create", "-size", "\(whole * 45 / 10_000_000 + 200)m", "-fs", "APFS", "-volname", "rhunt", "-ov", image])
            try tool("/usr/bin/hdiutil", ["attach", "-nobrowse", "-mountpoint", mount, image])
            let root = URL(fileURLWithPath: mount + "/run-recall-hunt-data"), temp = mount + "/tmp", ballast = mount + "/ballast"
            try FileManager.default.createDirectory(atPath: temp, withIntermediateDirectories: true)
            try tool("/bin/cp", ["-R", base.path, root.path])
            FileManager.default.createFile(atPath: ballast, contents: nil)
            let filler = try FileHandle(forWritingTo: URL(fileURLWithPath: ballast)), block = Data(count: 2_000_000)
            while freeBytes(mount) > Int(room * Double(whole)) {
                do { try filler.write(contentsOf: block); try filler.synchronize() } catch { break }
            }
            try filler.close()
            let env = ["TMPDIR": temp, "SQLITE_TMPDIR": temp], free = freeBytes(mount) / 1_000_000
            print("\(variant) with \(String(format: "%.2f", room))x free (\(free) MB): \(try child(["run", root.path, variant, "any"], env))")
            print("  free afterwards \(freeBytes(mount) / 1_000_000) MB; \(try child(["check", root.path], env))")
            try FileManager.default.removeItem(atPath: ballast)
            print("  with room again: \(try child(["run", root.path, variant], env))")
            print("  then: \(try child(["check", root.path], env))")
            try tool("/usr/bin/hdiutil", ["detach", "-force", mount])
            try? FileManager.default.removeItem(atPath: image)
        }
    }
}
func low(_ days: Int, _ only: Int, _ variants: [String]?) throws {
    try prepare(days, topUp: 3_400)
    for held in [only] {
        let p = Process(), pipe = Pipe()
        if held > 0 {
            p.executableURL = Bundle.main.executableURL
            p.arguments = ["hog", dir.path, "\(held)"]
            p.standardOutput = pipe
            try p.run()
            _ = pipe.fileHandleForReading.availableData
        }
        for n in 1...2 {
            for variant in variants ?? (n == 1 ? ["old", "new"] : ["new", "old"]) {
                print("starting \(variant) at \(Date()), swap \(swapUsed()) MB")
                let root = try fresh("low"), probe = Probe(), done = DispatchSemaphore(value: 0)
                Thread.detachNewThread {
                    while !probe.stop { probe.note("start") { try tool("/usr/bin/true", []) }; usleep(300_000) }
                    done.signal()
                }
                let said = try child(["run", root.path, variant])
                probe.stop = true
                done.wait()
                print("\(held) GB held by another app, run \(n) \(variant): \(said) | slowest start of another program \(String(format: "%.1f", (probe.worst["start"] ?? 0) / 1000)) s | other app \(held == 0 ? "none" : p.isRunning ? "alive" : "KILLED")")
                if n == 1 { print("  \(try child(["check", root.path]))") }
                drop(root)
            }
        }
        if held > 0, p.isRunning { p.terminate(); p.waitUntilExit() }
    }
}
switch command {
case "make": try make(Int(args[3])!, Int(args[4])!)
case "run": try run(args[3], args.count > 4 && args[4] == "any")
case "check": try check()
case "control": try control()
case "hog": hog(Double(args[3])!)
case "series": try series(Int(args[3])!, Int(args[4])!, args.count > 5 ? Int(args[5])! : 0)
case "audits": try audits(args[3], Int(args[4])!)
case "kills": try kills(args[3], Int(args[4])!, args[5], Int(args[6])!)
case "full": try full(Int(args[3])!, args[4])
case "low": try low(Int(args[3])!, Int(args[4])!, args.count > 5 ? [args[5]] : nil)
default: fatalError()
}
