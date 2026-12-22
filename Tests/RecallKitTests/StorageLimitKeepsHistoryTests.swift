import Foundation
import RecallCore
import Testing

@testable import RecallKit
@testable import RecallStorage

private let gigabyte: Int64 = 1_000_000_000

private struct History {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-limit-keeps-\(UUID().uuidString)")
    let database: RecallDatabase
    let media: MediaFolder
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let pieceBytes: Int64

    init(videoPerDay: Int64, days: Int) throws {
        database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        media = MediaFolder(dataDirectory: folder)
        pieceBytes = videoPerDay / 8
        for day in 0..<days {
            for piece in 0..<8 { try addVideo(at: Double(-day * 24 - piece - 1)) }
            try addAudio(at: Double(-day * 24) - 1.5)
            try addText(at: Double(-day * 24 - 2), "generated note from day \(day)")
        }
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }

    func date(_ hours: Double) -> Date { start.addingTimeInterval(hours * 3_600) }

    private func sparse(_ kind: MediaKind, _ date: Date, _ bytes: Int64, _ type: String) throws
        -> String
    {
        let path = media.newRelativePath(kind: kind, date: date, fileExtension: type)
        let url = try media.url(for: path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: UInt64(bytes))
        try file.close()
        return path
    }

    func addVideo(at hours: Double) throws {
        _ = try database.video.insertSegment(
            VideoSegment(
                displayID: 1,
                file: try sparse(.video, date(hours), pieceBytes, "mov"),
                startedAt: date(hours),
                endedAt: date(hours).addingTimeInterval(300),
                bytes: Int(pieceBytes),
                width: 2,
                height: 2
            )
        )
    }

    func addAudio(at hours: Double) throws {
        let segment = try database.audioSegments.insert(
            AudioSegment(
                stream: .mic,
                file: try sparse(.audio, date(hours), 9_000_000, "m4a"),
                startedAt: date(hours),
                endedAt: date(hours).addingTimeInterval(20),
                bytes: 9_000_000
            )
        )
        _ = try database.transcripts.insert(
            TranscriptRecord(
                audioSegmentID: segment.id,
                stream: .mic,
                startedAt: segment.startedAt,
                endedAt: segment.endedAt,
                text: "generated words"
            )
        )
    }

    func addText(at hours: Double, _ text: String) throws {
        try database.moments.insert(
            Moment(
                timestamp: date(hours),
                appName: "Notes",
                bundleID: "com.apple.Notes",
                windowTitle: "Generated",
                text: text,
                source: .accessibility
            )
        )
    }

    func videoFiles() throws -> Set<String> {
        let files = try database.video.segments(from: .distantPast, to: .distantFuture).map(\.file)
        return try Set(
            files.filter { FileManager.default.fileExists(atPath: try media.url(for: $0).path) }
        )
    }

    func audioCount() throws -> Int {
        try database.audioSegments.segments(from: .distantPast, to: .distantFuture).count
    }

    func textCount() throws -> Int {
        try database.moments.moments(from: .distantPast, to: .distantFuture).count
    }

    func used() throws -> Int64 {
        _ = try database.purgeDeletedContent(textDeleted: false)
        return try StorageUsage.measure(
            dataDirectory: folder,
            database: database,
            now: start,
            growth: false
        ).sizes.total
    }

    @discardableResult
    func clean(_ policy: RetentionPolicy = automatic(), at hours: Double = 0, free: Int64?) throws
        -> RetentionReport
    {
        try RetentionJob(
            database: database,
            mediaFolder: media,
            policy: policy,
            freeSpace: { _ in free }
        ).run(now: date(hours))
    }
}

private func automatic(oldText: Bool? = nil) -> RetentionPolicy { policy(nil, oldText: oldText) }

private func policy(_ limitGB: Double?, oldText: Bool? = nil) -> RetentionPolicy {
    var config = RecallConfig(
        dataDirectory: FileManager.default.temporaryDirectory,
        transcriptionTier: .heavy
    )
    config.storage.budgetGB = limitGB
    config.storage.deleteOldTextWhenFull = oldText
    return .resolve(config: config, hardware: .heavy)
}

@Test(arguments: [30, 5, 1, 0])
func aLowDiskDoesNotDeleteTheHistoryAlreadyThere(freeGB: Int64) throws {
    let history = try History(videoPerDay: 2_800_000_000, days: 13)
    defer { history.remove() }
    let before = try history.videoFiles()

    try history.clean(free: freeGB * gigabyte)

    #expect(try history.videoFiles() == before)
    #expect(try history.audioCount() == 13)
    #expect(try history.textCount() == 13)
}

@Test func aDiskThatIsFullForAnHourCostsNothing() throws {
    let history = try History(videoPerDay: 2_800_000_000, days: 13)
    defer { history.remove() }
    let before = try history.videoFiles()

    try history.clean(at: 0, free: 200 * gigabyte)
    try history.clean(at: 6, free: gigabyte)
    try history.clean(at: 12, free: 200 * gigabyte)

    #expect(try history.videoFiles() == before)
}

@Test func aDiskThatStaysFullDoesNotWearTheHistoryAway() throws {
    let history = try History(videoPerDay: 2_800_000_000, days: 12)
    defer { history.remove() }
    let before = try history.videoFiles()

    for run in 0..<5 { try history.clean(at: Double(run * 6), free: gigabyte) }

    #expect(try history.videoFiles() == before)
}

@Test func onALowDiskRecallStopsGrowing() throws {
    let history = try History(videoPerDay: 2_800_000_000, days: 11)
    defer { history.remove() }
    try history.clean(at: 0, free: gigabyte)
    let before = try history.videoFiles()
    let used = try history.used()
    var added = 0

    for run in 1...4 {
        for piece in 0..<2 {
            try history.addVideo(at: Double(run * 6 - piece - 1))
            added += 1
        }
        try history.clean(at: Double(run * 6), free: gigabyte)
        #expect(try history.used() <= used + history.pieceBytes / 10)
    }

    let lost = before.subtracting(try history.videoFiles()).count
    #expect(before.count == 88)
    #expect(lost >= added && lost <= added + 4)
}

@Test func textThatCannotBeDeletedDoesNotCostTheVideo() throws {
    let history = try History(videoPerDay: 160_000_000, days: 13)
    defer { history.remove() }
    try history.clean(at: 0, free: gigabyte)
    let before = try history.videoFiles()
    let used = try history.used()
    #expect(before.count == 104)
    var random = SystemRandomNumberGenerator()
    for note in 0..<100 {
        let words = (0..<8_000).map { _ in String(random.next() as UInt32, radix: 36) }
        try history.addText(at: 1 + Double(note) / 100, words.joined(separator: " "))
    }
    let added = try history.used() - used
    #expect(added > 5_000_000)

    try history.clean(at: 6, free: gigabyte)

    let lost = Int64(before.subtracting(try history.videoFiles()).count) * history.pieceBytes
    #expect(lost <= added + history.pieceBytes)
    #expect(try history.textCount() == 113)
}

@Test func oldTextAlsoStaysOnALowDiskWhenItMayBeDeleted() throws {
    let history = try History(videoPerDay: 2_800_000_000, days: 13)
    defer { history.remove() }
    let before = try history.videoFiles()

    try history.clean(automatic(oldText: true), free: gigabyte)

    #expect(try history.videoFiles() == before)
    #expect(try history.textCount() == 13)
}

@Test func aLowDiskStillKeepsTheLargestAutomaticLimit() throws {
    let history = try History(videoPerDay: 4_800_000_000, days: 13)
    defer { history.remove() }

    try history.clean(free: gigabyte)

    let used = try history.used()
    #expect(used <= 50 * gigabyte && used > 50 * gigabyte - history.pieceBytes)
}

@Test(arguments: [200, 1])
func aLimitSetByHandIsFollowedWhateverTheFreeSpace(freeGB: Int64) throws {
    let history = try History(videoPerDay: 2_800_000_000, days: 13)
    defer { history.remove() }
    let before = try history.videoFiles()

    try history.clean(policy(50), free: freeGB * gigabyte)
    #expect(try history.videoFiles() == before)

    try history.clean(policy(20), free: freeGB * gigabyte)
    let used = try history.used()
    #expect(used <= 20 * gigabyte && used > 20 * gigabyte - history.pieceBytes)
}

@Test func whatIsPastItsDateStillGoesOnALowDisk() throws {
    let history = try History(videoPerDay: 2_800_000_000, days: 16)
    defer { history.remove() }

    try history.clean(free: gigabyte)

    #expect(try history.videoFiles().count == 14 * 8)
}
