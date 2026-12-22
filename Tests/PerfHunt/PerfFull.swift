import Foundation
import RecallCore
import RecallKit

@testable import RecallStorage

struct Full {
    let folder: URL
    let hours: Double
    let journal: String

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
        let filled = fill()
        print("FULL\thours \(hours)\tjournal \(journal) \(journalBytes())\tfilled \(filled >> 20) MB\tfree \(free())")
        print("  SMALL 36 bytes\t\(smallFile(Data(UUID().uuidString.utf8)))")
        print("  SMALL empty\t\(smallFile(Data()))")
        for name in ["small-36", "small-0"] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        _ = fill()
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
            } catch { print("  RUN \(round)\tFAILED \(error)") }
            let media = try database.audioSegments.segments(
                from: .distantPast, to: .distantFuture
            ).count + database.video.segments(from: .distantPast, to: .distantFuture).count
            print("    free \(before) -> \(free())\tmedia rows \(media)\tjournal \(journalBytes())")
        }
    }
}
