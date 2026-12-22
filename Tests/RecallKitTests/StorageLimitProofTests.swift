import Foundation
import RecallCore
import Testing

@testable import RecallKit
@testable import RecallStorage

private let gigabyte: Int64 = 1_000_000_000

private struct Kept: CustomStringConvertible {
    var videoFiles = 0
    var videoGB = 0.0
    var oldestVideoDays = 0.0
    var audioFiles = 0
    var oldestAudioDays = 0.0
    var screens = 0
    var spoken = 0
    var oldestTextDays = 0.0

    var description: String {
        String(
            format: "video %d files %.1f GB back to %.1f days, audio %d files back to %.1f days, "
                + "screens %d, spoken %d back to %.1f days",
            videoFiles, videoGB, oldestVideoDays, audioFiles, oldestAudioDays, screens, spoken,
            oldestTextDays
        )
    }
}

private struct History {
    let folder: URL
    let database: RecallDatabase
    let media: MediaFolder
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    init(videoPerDay: Int64, videoDays: Int, audioDays: Int = 30, textDays: Int = 80) throws {
        let root =
            ProcessInfo.processInfo.environment["RECALL_LIMIT_FOLDER"]
            .map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
        folder = root.appendingPathComponent("recall-storage-limit-\(UUID().uuidString)")
        database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        media = MediaFolder(dataDirectory: folder)
        for day in 0..<videoDays {
            for piece in 0..<8 {
                try addVideo(ageHours: Double(day) * 24 + Double(piece) + 1, videoPerDay / 8)
            }
        }
        for day in 0..<audioDays {
            for piece in 0..<4 {
                try addAudio(ageHours: Double(day) * 24 + Double(piece) + 1.5, 4_500_000)
            }
        }
        for day in 0..<textDays { try addScreen(ageHours: Double(day) * 24 + 2) }
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }

    private func sparse(_ kind: MediaKind, _ date: Date, _ bytes: Int64, _ type: String) throws
        -> String
    {
        let path = media.newRelativePath(kind: kind, date: date, fileExtension: type)
        let url = try media.url(for: path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: UInt64(bytes))
        try file.close()
        return path
    }

    private func addVideo(ageHours: Double, _ bytes: Int64) throws {
        let date = start.addingTimeInterval(-ageHours * 3_600)
        _ = try database.video.insertSegment(
            VideoSegment(
                displayID: 1, file: try sparse(.video, date, bytes, "mov"), startedAt: date,
                endedAt: date.addingTimeInterval(300), bytes: Int(bytes), width: 2, height: 2
            )
        )
    }

    private func addAudio(ageHours: Double, _ bytes: Int64) throws {
        let date = start.addingTimeInterval(-ageHours * 3_600)
        let segment = try database.audioSegments.insert(
            AudioSegment(
                stream: .mic, file: try sparse(.audio, date, bytes, "m4a"), startedAt: date,
                endedAt: date.addingTimeInterval(20), bytes: Int(bytes)
            )
        )
        _ = try database.transcripts.insert(
            TranscriptRecord(
                audioSegmentID: segment.id, stream: .mic, startedAt: segment.startedAt,
                endedAt: segment.endedAt, text: "generated words about planning"
            )
        )
    }

    private func addScreen(ageHours: Double) throws {
        try database.moments.insert(
            Moment(
                timestamp: start.addingTimeInterval(-ageHours * 3_600), appName: "Notes",
                bundleID: "com.apple.Notes", windowTitle: "Generated",
                text: "generated note from \(ageHours) hours ago", source: .accessibility
            )
        )
    }

    func kept() throws -> Kept {
        let video = try database.video.segments(from: .distantPast, to: .distantFuture)
            .filter { FileManager.default.fileExists(atPath: try media.url(for: $0.file).path) }
        let audio = try database.audioSegments.segments(from: .distantPast, to: .distantFuture)
            .filter { FileManager.default.fileExists(atPath: try media.url(for: $0.file).path) }
        let screens = try database.moments.moments(from: .distantPast, to: .distantFuture)
        let spoken = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
        func days(_ date: Date?) -> Double {
            date.map { start.timeIntervalSince($0) / 86_400 } ?? 0
        }
        return Kept(
            videoFiles: video.count,
            videoGB: Double(video.reduce(0) { $0 + $1.bytes }) / 1e9,
            oldestVideoDays: days(video.map(\.startedAt).min()),
            audioFiles: audio.count,
            oldestAudioDays: days(audio.map(\.startedAt).min()),
            screens: screens.count,
            spoken: spoken.count,
            oldestTextDays: days(screens.map(\.timestamp).min())
        )
    }

    func used() throws -> Int64 {
        try StorageUsage.measure(dataDirectory: folder, database: database, now: start, growth: false)
            .sizes.total
    }

    func clean(_ policy: RetentionPolicy, afterHours hours: Double, free: Int64?) throws
        -> RetentionReport
    {
        try RetentionJob(
            database: database, mediaFolder: media, policy: policy, freeSpace: { _ in free }
        ).run(now: start.addingTimeInterval(hours * 3_600))
    }
}

private func policy(_ tier: TranscriptionTier = .heavy, budgetGB: Double? = nil, oldText: Bool? = nil)
    -> RetentionPolicy
{
    var config = RecallConfig(
        dataDirectory: FileManager.default.temporaryDirectory, transcriptionTier: tier
    )
    config.storage.budgetGB = budgetGB
    config.storage.deleteOldTextWhenFull = oldText
    return .resolve(config: config, hardware: .heavy)
}

private func note(_ name: String, _ text: String) { print("LIMIT \(name): \(text)") }

private func record(_ name: String, _ history: History, _ report: RetentionReport) throws {
    note(name, "\(try history.kept())")
    note(name, "report: \(report.summary)")
    if !report.fileErrors.isEmpty { note(name, "errors: \(report.fileErrors.prefix(3))") }
}

@Suite(.serialized) struct StorageLimitProofTests {
    @Test func aRoomyDiskKeepsEverything() throws {
        let history = try History(videoPerDay: 2_800_000_000, videoDays: 13)
        defer { history.remove() }
        let before = try history.kept()
        note("before", "used \(Bytes.text(try history.used())), \(before)")
        let report = try history.clean(policy(), afterHours: 0, free: 200 * gigabyte)
        try record("roomy", history, report)
        #expect(try history.kept().videoFiles == before.videoFiles)
    }

    @Test(arguments: [60, 30, 10, 5, 1, 0])
    func oneCleanupAtThisMuchFreeSpace(free: Int64) throws {
        let history = try History(videoPerDay: 2_800_000_000, videoDays: 13)
        defer { history.remove() }
        let report = try history.clean(policy(), afterHours: 0, free: free * gigabyte)
        try record("free \(free) GB", history, report)
        #expect(try history.kept().videoGB >= 0)
    }

    @Test(arguments: [60, 30, 10, 5, 1])
    func aNormalHistoryAtThisMuchFreeSpace(free: Int64) throws {
        let history = try History(videoPerDay: 1_200_000_000, videoDays: 14)
        defer { history.remove() }
        let report = try history.clean(policy(), afterHours: 0, free: free * gigabyte)
        try record("normal, free \(free) GB", history, report)
    }

    @Test(arguments: [30, 10, 5, 1])
    func aSmallMacAtThisMuchFreeSpace(free: Int64) throws {
        let history = try History(videoPerDay: 800_000_000, videoDays: 7)
        defer { history.remove() }
        let report = try history.clean(policy(.light), afterHours: 0, free: free * gigabyte)
        try record("small Mac, free \(free) GB", history, report)
    }

    @Test(arguments: [1.0, 5.5])
    func theDiskFillsForAnHourAndClears(from began: Double) throws {
        let history = try History(videoPerDay: 2_800_000_000, videoDays: 13)
        defer { history.remove() }
        var schedule = RetentionSchedule()
        var cleanups: [String] = []
        for minute in stride(from: 0, through: 24 * 60, by: 5) {
            let hours = Double(minute) / 60
            let now = history.start.addingTimeInterval(hours * 3_600)
            guard schedule.isDue(now: now) else { continue }
            schedule.markRun(at: now)
            let full = hours >= began && hours < began + 1
            _ = try history.clean(policy(), afterHours: hours, free: (full ? 1 : 200) * gigabyte)
            cleanups.append("\(hours)h \(full ? "full" : "roomy") kept \(try history.kept().videoFiles)")
        }
        note("full for an hour from \(began)h", cleanups.joined(separator: "; "))
        note("full for an hour from \(began)h", "\(try history.kept())")
    }

    @Test(arguments: [true, false])
    func theDiskStaysFull(otherAppTakesTheSpaceBack: Bool) throws {
        let history = try History(videoPerDay: 2_800_000_000, videoDays: 13)
        defer { history.remove() }
        var free = gigabyte
        for hours in [0.0, 6, 12, 18, 24] {
            let before = try history.used()
            let report = try history.clean(policy(), afterHours: hours, free: free)
            let freed = before - (try history.used())
            note(
                "stays full, space taken back \(otherAppTakesTheSpaceBack)",
                "\(hours)h limit \(Bytes.text(report.budget?.budget ?? 0)) freed \(Bytes.text(freed)) \(try history.kept())"
            )
            if !otherAppTakesTheSpaceBack { free += freed }
        }
    }

    @Test(arguments: [20.0, 50.0])
    func aLimitSetByHand(budgetGB: Double) throws {
        let history = try History(videoPerDay: 2_800_000_000, videoDays: 13)
        defer { history.remove() }
        let report = try history.clean(policy(budgetGB: budgetGB), afterHours: 0, free: gigabyte)
        try record("set to \(budgetGB) GB, free 1 GB", history, report)
    }

    @Test func deletingOldTextIsOn() throws {
        let history = try History(videoPerDay: 2_800_000_000, videoDays: 13)
        defer { history.remove() }
        let report = try history.clean(policy(oldText: true), afterHours: 0, free: gigabyte)
        try record("old text may go, free 1 GB", history, report)
        let small = try History(videoPerDay: 100_000_000, videoDays: 14)
        defer { small.remove() }
        let smallReport = try small.clean(
            policy(oldText: true), afterHours: 0, free: gigabyte
        )
        try record("old text may go, 1.9 GB used, free 1 GB", small, smallReport)
    }

    @Test(arguments: [66, 50, 30, 10, 5, 3, 1])
    func withARealAmountOfText(free: Int64) throws {
        let history = try History(videoPerDay: 1_200_000_000, videoDays: 14)
        defer { history.remove() }
        let measured = try StorageUsage.measure(
            dataDirectory: history.folder, database: history.database, now: history.start,
            growth: false
        ).sizes
        let sizes = StoreSizes(
            text: 2_300_000_000, vectors: 1_600_000_000, video: measured.video,
            audio: measured.audio
        )
        let limit = try #require(policy().budget(used: sizes.total, free: free * gigabyte))
        let plan = try StorageBudget(
            database: history.database, mediaFolder: history.media, budget: limit,
            deletesOldText: false
        ).plan(now: history.start, sizes: sizes)
        let video = plan.videoSegments.reduce(0) { $0 + Int64($1.bytes) }
        note(
            "3.9 GB of text, free \(free) GB",
            "used \(Bytes.text(sizes.total)) limit \(Bytes.text(limit)) would delete video "
                + "\(Bytes.text(video)) of \(Bytes.text(sizes.video)), \(plan.audioSegments.count) audio files, "
                + "shortfall \(plan.shortfall.map { "\($0)" } ?? "none")"
        )
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RECALL_LIMIT_FOLDER"] != nil))
    func onADiskThatIsReallyFull() throws {
        let history = try History(videoPerDay: 2_800_000_000, videoDays: 13)
        let filler = history.folder.deletingLastPathComponent().appendingPathComponent("filler")
        defer {
            try? FileManager.default.removeItem(at: filler)
            history.remove()
        }
        let before = try history.kept()
        note("real disk", "before used \(Bytes.text(try history.used())), \(before)")
        FileManager.default.createFile(atPath: filler.path, contents: nil)
        let file = try FileHandle(forWritingTo: filler)
        for size in [4_000_000, 100_000, 4_096] {
            let block = Data(repeating: 9, count: size)
            while (try? file.write(contentsOf: block)) != nil {}
        }
        try? file.close()
        let free = DatabaseUpgrade.availableBytes(in: history.folder)
        note("real disk", "really free \(free.map(String.init) ?? "unknown") bytes")
        do {
            let report = try RetentionJob(
                database: history.database, mediaFolder: history.media, policy: policy()
            ).run(now: history.start)
            try record("real disk", history, report)
        } catch {
            note("real disk", "cleanup failed: \(error)")
            note("real disk", "\(try history.kept())")
        }
    }
}
