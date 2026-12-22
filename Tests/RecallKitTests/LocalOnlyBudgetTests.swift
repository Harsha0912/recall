import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallDrive
@testable import RecallKit

private let movieBytes = 200_000
private let pageBytes = 1_000

private struct LocalOnlyFixture {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-local-only-tests-\(UUID().uuidString)")
    let database: RecallDatabase
    let files: EncryptedFileStore
    let sealed: EncryptedFileStore
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        let key = DatabaseKey.random()
        files = try EncryptedFileStore(dataDirectory: folder, key: key)
        sealed = try EncryptedFileStore(
            dataDirectory: folder.appendingPathComponent("coverage"),
            key: key
        )
    }

    var media: MediaFolder { MediaFolder(dataDirectory: folder) }

    func hoursAgo(_ hours: Double) -> Date {
        now.addingTimeInterval(-hours * 60 * 60)
    }

    func url(_ path: String) -> URL {
        folder.appendingPathComponent(path)
    }

    @discardableResult
    func write(_ path: String, bytes: Int) throws -> Int {
        let data = Data(repeating: 7, count: bytes)
        let coverage = "coverage/"
        if path.hasPrefix(coverage) {
            try sealed.write(data, at: String(path.dropFirst(coverage.count)))
        } else {
            try files.write(data, at: path)
        }
        return try size(path)
    }

    func size(_ path: String) throws -> Int {
        try url(path).resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    }

    func page(of movie: String) -> String {
        coverage(movie, kind: "page", leaf: "cov.enc")
    }

    func local(of movie: String) -> String {
        coverage(movie, kind: "local", leaf: "mp4.enc")
    }

    func coverage(_ movie: String, kind: String, leaf: String) -> String {
        let parts = movie.split(separator: "/").map(String.init)
        let id = parts[3].split(separator: ".")[0]
        return "coverage/media/\(kind)/\(parts[2])/\(id).\(leaf)"
    }

    func row(_ file: String, from start: Date, minutes: Double, bytes: Int, size: Int) throws
        -> VideoSegment
    {
        try database.video.insertSegment(
            VideoSegment(
                displayID: 1,
                file: file,
                startedAt: start,
                endedAt: start.addingTimeInterval(minutes * 60),
                bytes: bytes,
                width: size,
                height: size
            )
        )
    }

    @discardableResult
    func addVideo(hoursAgo hours: Double) throws -> (segment: VideoSegment, page: String) {
        let start = hoursAgo(hours)
        let file = media.newRelativePath(kind: .video, date: start, fileExtension: "mp4")
        let bytes = try write(file, bytes: movieBytes)
        try write(page(of: file), bytes: pageBytes)
        let segment = try row(file, from: start, minutes: 5, bytes: bytes, size: 2)
        _ = try database.video.insertFrame(
            FrameRecord(
                capturedAt: start,
                displayID: 1,
                videoSegmentID: try #require(segment.id),
                offsetMilliseconds: 0
            )
        )
        return (segment, page(of: file))
    }

    @discardableResult
    func addLocalOnly(hoursAgo hours: Double) throws -> [String] {
        let start = hoursAgo(hours)
        let file = media.newRelativePath(kind: .video, date: start, fileExtension: "mp4")
        let bytes = try write(local(of: file), bytes: movieBytes)
        try write(page(of: file), bytes: pageBytes)
        _ = try row(file, from: start, minutes: 5, bytes: bytes, size: 2)
        return [local(of: file), page(of: file)]
    }

    @discardableResult
    func addGap(hoursAgo hours: Double, minutes: Double = 60) throws -> String {
        let start = hoursAgo(hours)
        let file = media.newRelativePath(kind: .video, date: start, fileExtension: "mp4")
        try write(page(of: file), bytes: pageBytes)
        _ = try row(file, from: start, minutes: minutes, bytes: 0, size: 0)
        return page(of: file)
    }

    func addMoment(hoursAgo hours: Double) throws {
        try database.moments.insert(
            Moment(
                timestamp: hoursAgo(hours),
                appName: "Notes",
                bundleID: "com.apple.Notes",
                windowTitle: "Untitled",
                text: "a generated note",
                source: .accessibility
            )
        )
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: url(path).path)
    }

    func total() throws -> Int64 {
        try database.purgeDeletedContent(textDeleted: false)
        return try StorageUsage.measure(dataDirectory: folder, database: database, now: now).sizes
            .total
    }

    func segmentCount() throws -> Int {
        try database.video.segments(from: .distantPast, to: .distantFuture).count
    }

    func job(budget: Int64?, videoDays: Int = 3_650, deletesOldText: Bool = false)
        -> RetentionJob
    {
        RetentionJob(
            database: database,
            mediaFolder: media,
            policy: RetentionPolicy(
                videoDays: videoDays,
                audioDays: 3_650,
                budgetBytes: budget,
                deletesOldTextWhenFull: deletesOldText
            )
        )
    }
}

@Test func witnessRowsExpireByAgeWithoutTouchingOtherHistory() throws {
    let fixture = try LocalOnlyFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    try fixture.addLocalOnly(hoursAgo: 5 * 24)
    try fixture.addGap(hoursAgo: 4 * 24)
    let recentLocal = try fixture.addLocalOnly(hoursAgo: 24)
    let recentGap = try fixture.addGap(hoursAgo: 30)
    let kept = [try fixture.addVideo(hoursAgo: 48), try fixture.addVideo(hoursAgo: 36)]
    try fixture.addMoment(hoursAgo: 40)
    let budget = try fixture.total()

    let report = try fixture.job(budget: budget, videoDays: 3, deletesOldText: true)
        .run(now: fixture.now)

    #expect(report.fileErrors.isEmpty)
    #expect(report.budget?.isOver == false)
    #expect(report.budget?.videoSegments.isEmpty == true)
    #expect(try fixture.segmentCount() == 4)
    #expect(kept.allSatisfy { fixture.exists($0.segment.file) && fixture.exists($0.page) })
    #expect((recentLocal + [recentGap]).allSatisfy(fixture.exists))
    #expect(try fixture.database.moments.count() == 1)
}

@Test func localOnlyBytesPayForThemselvesBeforeShareableVideoOrText() throws {
    let fixture = try LocalOnlyFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let local = try fixture.addLocalOnly(hoursAgo: 100)
    try fixture.addVideo(hoursAgo: 80)
    try fixture.addVideo(hoursAgo: 60)
    try fixture.addMoment(hoursAgo: 90)
    let budget = try fixture.total() - Int64(movieBytes) / 2

    let report = try fixture.job(budget: budget, deletesOldText: true).run(now: fixture.now)

    let result = try #require(report.budget)
    #expect(result.videoSegments.isEmpty)
    #expect(result.localOnly == 1)
    #expect(result.textRecords == 0)
    #expect(result.errors.isEmpty)
    #expect(!result.isOver)
    #expect(local.allSatisfy { !fixture.exists($0) })
    #expect(try fixture.segmentCount() == 2)
    #expect(try fixture.database.moments.count() == 1)
    #expect(result.summary.contains("1 local-only video record"))
}

@Test func theOldestVisualGoesFirstWhicheverKindItIs() throws {
    let fixture = try LocalOnlyFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let oldestLocal = try fixture.addLocalOnly(hoursAgo: 100)
    let older = try fixture.addVideo(hoursAgo: 80)
    let newerLocal = try fixture.addLocalOnly(hoursAgo: 60)
    let newer = try fixture.addVideo(hoursAgo: 40)
    let budget = try fixture.total() - Int64(movieBytes) * 3 / 2

    let report = try fixture.job(budget: budget).run(now: fixture.now)

    let result = try #require(report.budget)
    #expect(result.videoSegments.map(\.id) == [older.segment.id])
    #expect(result.localOnly == 1)
    #expect(!result.isOver)
    #expect(oldestLocal.allSatisfy { !fixture.exists($0) })
    #expect(!fixture.exists(older.segment.file) && !fixture.exists(older.page))
    #expect(newerLocal.allSatisfy(fixture.exists))
    #expect(fixture.exists(newer.segment.file) && fixture.exists(newer.page))
}

@Test func onALowDiskLocalOnlyVideoThatEndedTogetherFitsOrStays() throws {
    let fixture = try LocalOnlyFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    func grow(_ path: String, to bytes: UInt64) throws {
        let file = try FileHandle(forWritingTo: fixture.url(path))
        try file.truncate(atOffset: bytes)
        try file.close()
    }
    let together = [
        try fixture.addLocalOnly(hoursAgo: 100), try fixture.addLocalOnly(hoursAgo: 100),
    ]
    let later = try fixture.addLocalOnly(hoursAgo: 90)
    for files in together + [later] { try grow(files[0], to: 600_000_000) }
    let start = fixture.hoursAgo(1)
    let recent = fixture.media.newRelativePath(kind: .video, date: start, fileExtension: "mp4")
    try fixture.write(recent, bytes: movieBytes)
    try grow(recent, to: 1_300_000_000)
    _ = try fixture.row(recent, from: start, minutes: 5, bytes: 1_300_000_000, size: 2)
    let total = try fixture.total()
    #expect(total > 3_100_000_000)

    func clean(added: Int64) throws -> BudgetReport {
        let report = try RetentionJob(
            database: fixture.database,
            mediaFolder: fixture.media,
            policy: RetentionPolicy(
                videoDays: 3_650,
                audioDays: 3_650,
                budgetBytes: 50_000_000_000,
                fitsFreeSpace: true
            ),
            lastCleanup: CleanupMark(at: fixture.hoursAgo(6), used: total - added),
            freeSpace: { _ in 0 }
        ).run(now: fixture.now)
        return try #require(report.budget)
    }

    let small = try clean(added: 700_000_000)
    #expect(small.localOnly == 0)
    #expect(small.summary.contains("Nothing was deleted. What was added counts"))
    #expect(together.joined().allSatisfy(fixture.exists))

    #expect(try clean(added: 1_250_000_000).localOnly == 2)
    #expect(together.joined().allSatisfy { !fixture.exists($0) })
    #expect(later.allSatisfy(fixture.exists))
}

@Test func localOnlyFromTheLastDayIsNeverDeletedForBudget() throws {
    let fixture = try LocalOnlyFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let recent = try fixture.addLocalOnly(hoursAgo: 10) + fixture.addLocalOnly(hoursAgo: 5)
    let budget = try fixture.total() - Int64(movieBytes)

    let report = try fixture.job(budget: budget).run(now: fixture.now)

    let result = try #require(report.budget)
    #expect(result.localOnly == 0)
    #expect(result.shortfall != nil)
    #expect(recent.allSatisfy(fixture.exists))
    #expect(try fixture.segmentCount() == 2)
}

@Test(arguments: [false, true])
func retentionExpiresLocalOnlyAtTheVideoCutoff(keepsMedia: Bool) throws {
    let fixture = try LocalOnlyFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let expired = try fixture.addLocalOnly(hoursAgo: 5 * 24) + [fixture.addGap(hoursAgo: 4 * 24)]
    let old = try fixture.addVideo(hoursAgo: 5 * 24)
    let recentLocal = try fixture.addLocalOnly(hoursAgo: 24)
    let recent = try fixture.addVideo(hoursAgo: 24)

    let report = try fixture.job(budget: nil, videoDays: 3)
        .run(now: fixture.now, keepsMedia: keepsMedia)

    #expect(report.localOnly == 2)
    #expect(report.fileErrors.isEmpty)
    #expect(report.videoSegments.map(\.id) == (keepsMedia ? [] : [old.segment.id]))
    #expect(report.filesDeleted == (keepsMedia ? 0 : 1))
    #expect(expired.allSatisfy { !fixture.exists($0) })
    #expect(recentLocal.allSatisfy(fixture.exists))
    #expect(fixture.exists(recent.segment.file) && fixture.exists(recent.page))
    #expect(fixture.exists(old.segment.file) == keepsMedia)
    #expect(fixture.exists(old.page) == keepsMedia)
    #expect(try fixture.segmentCount() == (keepsMedia ? 3 : 2))
    #expect(report.summary.contains("2 local-only video records older than 3 days"))
}

@Test func aDryRunDeletesNothingAndNeverOffersLocalOnlyToDrive() throws {
    let fixture = try LocalOnlyFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let expiring = try fixture.addLocalOnly(hoursAgo: 5 * 24)
    let old = try fixture.addVideo(hoursAgo: 5 * 24)
    let budgeted = try fixture.addLocalOnly(hoursAgo: 2 * 24)
    let budget = try fixture.total() - Int64(movieBytes) * 5 / 2

    let report = try fixture.job(budget: budget, videoDays: 3)
        .run(now: fixture.now, dryRun: true)

    #expect(report.localOnly == 1)
    #expect(report.videoSegments.map(\.id) == [old.segment.id])
    #expect(report.budget?.localOnly == 1)
    #expect(report.budget?.videoSegments.isEmpty == true)
    #expect(MediaArchiver.files(goingIn: report) == [old.segment.file])
    #expect((expiring + budgeted + [old.segment.file, old.page]).allSatisfy(fixture.exists))
    #expect(try fixture.segmentCount() == 3)
}

@Test func textDeletionCountsAnOverlappingWitnessApartFromVideoFiles() throws {
    let fixture = try LocalOnlyFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let gap = try fixture.addGap(hoursAgo: 40, minutes: 24 * 60)
    for minute in stride(from: 0.0, to: 300, by: 3) {
        try fixture.addMoment(hoursAgo: 30 - minute / 60)
    }
    let budget = try fixture.total() / 2

    let report = try fixture.job(budget: budget, deletesOldText: true).run(now: fixture.now)

    let result = try #require(report.budget)
    #expect(result.textRecords > 0)
    #expect(result.videoSegments.isEmpty)
    #expect(result.localOnly == 1)
    #expect(result.errors.isEmpty)
    #expect(!fixture.exists(gap))
}

@Test(arguments: [false, true])
func keepingMediaForDriveFreesLocalOnlyOnlyInAgeOrder(localIsOlder: Bool) throws {
    let fixture = try LocalOnlyFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let held = try fixture.addVideo(hoursAgo: localIsOlder ? 60 : 100)
    let local = try fixture.addLocalOnly(hoursAgo: localIsOlder ? 100 : 60)
    try fixture.addMoment(hoursAgo: 80)
    let budget = try fixture.total() - Int64(held.segment.bytes) / 2

    let report = try fixture.job(budget: budget, deletesOldText: true)
        .run(now: fixture.now, keepsMedia: true)

    let result = try #require(report.budget)
    #expect(result.videoSegments.isEmpty)
    #expect(result.localOnly == (localIsOlder ? 1 : 0))
    #expect(result.textRecords == 0)
    #expect(local.allSatisfy { fixture.exists($0) != localIsOlder })
    #expect(fixture.exists(held.segment.file) && fixture.exists(held.page))
    #expect(try fixture.database.moments.count() == 1)
}

private final class RecordingDrive: DriveTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [String] = []
    private var headerNames: Set<String> = []
    private var stored: [[String: String]] = []
    private var sessions: [String: String] = [:]

    var calls: [String] { lock.withLock { sent.map { String($0.prefix { $0 != " " }) } } }
    var everything: String { lock.withLock { sent.joined(separator: "\n") } }
    var headers: Set<String> { lock.withLock { headerNames } }
    var names: [String] { lock.withLock { stored.compactMap { $0["name"] } } }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        lock.withLock {
            record(request)
            let url = request.url ?? URL(fileURLWithPath: "/")
            switch request.httpMethod ?? "" {
            case "GET":
                return reply(url, 200, ["files": stored])
            case "POST":
                let body = request.httpBody.flatMap {
                    try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
                }
                let session = "https://upload.invalid/session/\(sessions.count)"
                sessions[session] = body?["name"] as? String
                return reply(url, 200, [:], location: session)
            case "DELETE":
                stored.removeAll { $0["id"] == url.lastPathComponent }
                return reply(url, 204, [:])
            default:
                return reply(url, 500, [:])
            }
        }
    }

    func upload(for request: URLRequest, fromFile file: URL) async throws -> (Data, URLResponse) {
        let md5 = try DriveClient.md5(of: file)
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        return lock.withLock {
            record(request)
            let url = request.url ?? URL(fileURLWithPath: "/")
            guard let name = sessions[url.absoluteString] else { return reply(url, 500, [:]) }
            let copy = [
                "id": "copy\(stored.count)", "name": name, "size": "\(size)", "md5Checksum": md5,
            ]
            stored.append(copy)
            return reply(url, 200, copy)
        }
    }

    func download(for request: URLRequest) async throws -> (URL, URLResponse) {
        lock.withLock { record(request) }
        throw DriveError.signedOut
    }

    private func record(_ request: URLRequest) {
        let fields = request.allHTTPHeaderFields ?? [:]
        headerNames.formUnion(fields.keys)
        let body = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
        sent.append(
            "\(request.httpMethod ?? "") \(request.url?.absoluteString ?? "") "
                + fields.values.sorted().joined(separator: " ") + " " + body
        )
    }

    private func reply(_ url: URL, _ status: Int, _ json: Any, location: String? = nil)
        -> (Data, URLResponse)
    {
        let data = (try? JSONSerialization.data(withJSONObject: json)) ?? Data()
        let headers = location.map { ["Location": $0] } ?? [:]
        let response =
            HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)
            ?? URLResponse()
        return (data, response)
    }
}

private func witnessIDs(_ paths: [String]) -> [String] {
    paths.compactMap { path in
        path.split(separator: "/").last?.split(separator: ".").first.map(String.init)
    }
}

@Test func driveBackupOffloadDeleteAndForgetNeverSendAWitnessName() async throws {
    let fixture = try LocalOnlyFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    try GoogleDriveSwitch.set(true, in: fixture.folder)
    let expired = try fixture.addLocalOnly(hoursAgo: 5 * 24) + [fixture.addGap(hoursAgo: 4 * 24)]
    let recent = try fixture.addLocalOnly(hoursAgo: 3) + [fixture.addGap(hoursAgo: 2)]
    let old = try fixture.addVideo(hoursAgo: 5 * 24)
    let fresh = try fixture.addVideo(hoursAgo: 3.5)
    let drive = RecordingDrive()
    let archiver = MediaArchiver(
        drive: DriveClient(transport: drive, accessToken: { "t" }),
        mediaFolder: fixture.media
    )

    let backup = try await archiver.backUp(fixture.database, finishedBefore: fixture.now)
    let offload = try await archiver.offload(
        fixture.job(budget: nil, videoDays: 3),
        now: fixture.now
    )
    let deletion = try RecentDeleter(database: fixture.database, mediaFolder: fixture.media)
        .delete(from: fixture.hoursAgo(4), to: fixture.now)
    let forget = try await archiver.forgetPending()

    let sent = drive.everything
    #expect(Set(backup.uploaded) == [old.segment.file, fresh.segment.file])
    #expect(offload.archive.offloaded == [old.segment.file])
    #expect(!fixture.exists(old.segment.file))
    #expect(offload.retention.localOnly == 2)
    #expect(deletion.fileErrors.isEmpty)
    #expect(forget.forgotten == [fresh.segment.file] && forget.errors.isEmpty)
    #expect(drive.names == [old.segment.file])
    #expect(drive.calls.filter { $0 == "DELETE" }.count == 1)
    #expect(witnessIDs(expired + recent).allSatisfy { !sent.contains($0) })
    #expect(!sent.contains("coverage"))
    #expect(
        drive.headers.isSubset(of: [
            "Authorization", "Content-Type", "X-Upload-Content-Type", "X-Upload-Content-Length",
        ])
    )
    #expect((expired + recent).allSatisfy { !fixture.exists($0) })
    #expect(try DriveForgetList.loadPending(in: fixture.folder).isEmpty)
}

@Test func oneBudgetPassRemovesEncryptedPagesAndCountsTheirBytes() throws {
    let fixture = try LocalOnlyFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let shareable = try fixture.addVideo(hoursAgo: 100)
    let local = try fixture.addLocalOnly(hoursAgo: 90)
    let gap = try fixture.addGap(hoursAgo: 80)
    let kept = try fixture.addVideo(hoursAgo: 40)
    let gone = [shareable.segment.file, shareable.page] + local
    let goneBytes = try gone.reduce(0) { try $0 + fixture.size($1) }
    let videoBefore = try StorageUsage.measure(dataDirectory: fixture.folder, database: nil)
        .sizes.video
    let budget = try fixture.total() - Int64(shareable.segment.bytes) - 1

    let report = try fixture.job(budget: budget).run(now: fixture.now)

    let result = try #require(report.budget)
    let videoAfter = try StorageUsage.measure(dataDirectory: fixture.folder, database: nil)
        .sizes.video
    #expect(result.videoSegments.map(\.id) == [shareable.segment.id])
    #expect(result.localOnly == 1)
    #expect(result.errors.isEmpty && report.fileErrors.isEmpty)
    #expect(gone.allSatisfy { !fixture.exists($0) })
    #expect(fixture.exists(gap))
    #expect(fixture.exists(kept.segment.file) && fixture.exists(kept.page))
    #expect(videoBefore - videoAfter == Int64(goneBytes))
    #expect(result.after == (try fixture.total()))
    #expect(!result.isOver)
}
