import Foundation
import RecallCore
import RecallKit

@testable import RecallStorage

struct Full {
    let folder: URL
    let hours: Double
    let journal: String
    var room = 0
    var probes = false

    func free() -> Int64 {
        var info = statfs()
        guard statfs(folder.path, &info) == 0 else { return -1 }
        return Int64(info.f_bavail) * Int64(info.f_bsize)
    }

    func fill() -> Int {
        let path = folder.deletingLastPathComponent().appendingPathComponent("filler").path
        let file = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard file >= 0 else { return -1 }
        defer { close(file) }
        var written = 0
        for size in [4 << 20, 64 << 10, 4_096, 512, 1] {
            let block = [UInt8](repeating: UInt8(size % 251), count: size)
            var failures = 0
            while failures < 3 {
                let count = write(file, block, size)
                if count > 0 { written += count } else { failures += 1; _ = fsync(file) }
            }
        }
        return written
    }

    func smallFile(_ contents: Data) -> String {
        let url = folder.appendingPathComponent("small-\(contents.count)")
        let made = FileManager.default.createFile(atPath: url.path, contents: contents)
        let size = (try? Data(contentsOf: url))?.count
        var flushed: [String] = []
        for (path, mode) in [(url.path, O_RDONLY), (folder.path, O_EXEC | O_DIRECTORY)] {
            let file = open(path, mode)
            guard file >= 0 else { flushed.append("open \(errno)"); continue }
            let full = fcntl(file, F_FULLFSYNC) == 0
            let plain = fsync(file) == 0
            flushed.append("full \(full) plain \(plain)")
            close(file)
        }
        return "made \(made) size \(size ?? -1) flush \(flushed)"
    }

    func probe(_ urls: [URL]) {
        for (index, url) in urls.enumerated() {
            _ = fill()
            let before = free()
            let moved = url.deletingLastPathComponent().appendingPathComponent(".moved-\(index)")
            var line = "  PROBE \(index)"
            for step in index == 0 ? ["rename", "truncate", "unlink"] : ["truncate", "rename", "unlink"] {
                let current = FileManager.default.fileExists(atPath: moved.path) ? moved : url
                errno = 0
                let code =
                    step == "rename"
                    ? rename(url.path, moved.path)
                    : step == "truncate" ? truncate(current.path, 0) : unlink(current.path)
                let problem = code == 0 ? "ok" : "errno \(errno)"
                sync()
                line += "\t\(step) \(problem) free \((free() - before) >> 10) KB"
            }
            print(line)
        }
    }

    func left(_ database: RecallDatabase, now: Date) throws -> String {
        let cutoff = now.addingTimeInterval(-14 * 86_400)
        let audio = try database.audioSegments.segments(from: .distantPast, to: .distantFuture)
        let video = try database.video.segments(from: .distantPast, to: .distantFuture)
        func onDisk(_ files: [String]) -> Int {
            files.filter {
                FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
            }.count
        }
        let old = video.filter { $0.endedAt < cutoff }.map(\.file)
        let new = video.filter { $0.endedAt >= cutoff }.map(\.file)
        return "audio \(audio.count)/\(onDisk(audio.map(\.file))) old video \(old.count)/\(onDisk(old)) "
            + "new video \(new.count)/\(onDisk(new)) moments \(try database.moments.count())"
    }

    func save(_ database: RecallDatabase, _ files: EncryptedFileStore, at date: Date) -> String {
        do {
            let path = try files.write(
                Data(repeating: 3, count: 1 << 20), kind: .audio, startedAt: date,
                fileExtension: "m4a")
            try database.audioSegments.insert(
                AudioSegment(
                    stream: .mic, file: path, startedAt: date, endedAt: date.addingTimeInterval(5),
                    bytes: 1 << 20))
            try database.moments.insert(
                Moment(
                    timestamp: date, appName: "After", bundleID: "after", windowTitle: "after",
                    text: "saved afterwards", source: .accessibility))
            return "ok"
        } catch { return "FAILED \(error)" }
    }

    func journalBytes() -> Int {
        let path = folder.appendingPathComponent(RecallDatabase.fileName + "-wal").path
        return ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int) ?? -1
    }

    func run() throws {
        let database = try Perf.open(folder)
        let files = try EncryptedFileStore(
            dataDirectory: folder,
            key: Data(repeating: 7, count: 32),
            playbackFolder: folder.appendingPathComponent("playback")
        )
        let first = try database.database.prepare("SELECT min(timestamp) FROM moments")
        guard try first.step() else { fatalError("empty") }
        let oldest = first.date(at: 0)
        try first.reset()
        let now = oldest.addingTimeInterval(hours * 3_600 + 86_400)
        for index in 0..<10 {
            for (kind, days) in [("audio", 100.0), ("video", 100.0), ("video", 5.0)] {
                let start = now.addingTimeInterval(-days * 86_400 + Double(index) * 600)
                let bytes = Data(repeating: UInt8(index), count: 1 << 20)
                let end = start.addingTimeInterval(300)
                if kind == "audio" {
                    let path = try files.write(
                        bytes, kind: .audio, startedAt: start, fileExtension: "m4a")
                    try database.audioSegments.insert(
                        AudioSegment(
                            stream: .mic, file: path, startedAt: start, endedAt: end,
                            bytes: bytes.count))
                } else {
                    let path = try files.write(
                        bytes, kind: .video, startedAt: start, fileExtension: "mov")
                    _ = try database.video.insertSegment(
                        VideoSegment(
                            displayID: 1, file: path, startedAt: start, endedAt: end,
                            bytes: bytes.count, width: 2, height: 2))
                }
            }
        }
        let checkpoint = try database.database.prepare("PRAGMA wal_checkpoint(TRUNCATE)")
        _ = try checkpoint.step()
        try checkpoint.reset()
        if journal == "used" {
            for index in 0..<40 {
                var random = PerfRandom(state: UInt64(index + 1))
                try database.moments.insert(
                    Moment(
                        timestamp: now.addingTimeInterval(Double(index)),
                        appName: "Live",
                        bundleID: "live",
                        windowTitle: "live",
                        text: (0..<4).map { _ in PerfText.block(&random) }.joined(),
                        source: .accessibility
                    )
                )
            }
        }
        let cushion = folder.deletingLastPathComponent().appendingPathComponent("cushion")
        if room > 0 { try Data(repeating: 9, count: room << 20).write(to: cushion) }
        var spare: [URL] = []
        if probes {
            for index in 0..<4 {
                let url = folder.appendingPathComponent("probe-\(index)")
                try Data(repeating: 5, count: 1 << 20).write(to: url)
                spare.append(url)
            }
        }
        let filled = fill()
        print("FULL\thours \(hours)\tjournal \(journal) \(journalBytes())\troom \(room) MB\tfilled \(filled >> 20) MB\tfree \(free())")
        print("  SMALL 36 bytes\t\(smallFile(Data(UUID().uuidString.utf8)))")
        print("  SMALL empty\t\(smallFile(Data()))")
        for name in ["small-36", "small-0"] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        if probes { return probe(spare) }
        _ = fill()
        try? FileManager.default.removeItem(at: cushion)
        sync()
        print("  START\tfree \(free() >> 20) MB\t\(try left(database, now: now))")
        let used = try StorageUsage.measure(dataDirectory: folder, database: database, now: now)
            .sizes.total
        let job = RetentionJob(
            database: database,
            mediaFolder: MediaFolder(dataDirectory: folder),
            policy: RetentionPolicy(
                videoDays: 14,
                audioDays: 30,
                textDays: 1,
                budgetBytes: used - (25 << 20)
            )
        )
        for round in 1...3 {
            let before = free()
            do {
                let report = try job.run(now: now)
                print(
                    "  RUN \(round)\ttext \(report.textRecords) audio \(report.audioSegments.count) "
                        + "video \(report.videoSegments.count) files \(report.filesDeleted) "
                        + "errors \(report.fileErrors.count) limit video "
                        + "\(report.budget?.videoSegments.count ?? -1) limit errors "
                        + "\(report.budget?.errors ?? []) pending \(database.hasPendingPurge)"
                )
                if round == 1 { print("    SAYS \(report.summary)") }
            } catch { print("  RUN \(round)\tFAILED \(error)") }
            print("    free \(before) -> \(free())\tjournal \(journalBytes())\t\(try left(database, now: now))")
        }
        print("  SAVE AFTERWARDS\t\(save(database, files, at: now.addingTimeInterval(60)))")
    }
}
