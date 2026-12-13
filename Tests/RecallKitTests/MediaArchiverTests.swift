import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallDrive
@testable import RecallKit

private final class ScriptedDrive: DriveTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [(status: Int, location: String?, body: String)]
    private var methods: [String] = []

    init(_ answers: [(status: Int, location: String?, body: String)]) {
        self.answers = answers
    }

    var calls: [String] { lock.withLock { methods } }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        answer(request)
    }

    func upload(for request: URLRequest, fromFile file: URL) async throws
        -> (Data, URLResponse)
    {
        answer(request)
    }

    private func answer(_ request: URLRequest) -> (Data, URLResponse) {
        lock.withLock {
            methods.append(request.httpMethod ?? "")
            let next: (status: Int, location: String?, body: String) =
                answers.isEmpty ? (500, nil, "") : answers.removeFirst()
            let headers = next.location.map { ["Location": $0] } ?? [:]
            let response =
                HTTPURLResponse(
                    url: request.url ?? URL(fileURLWithPath: "/"),
                    statusCode: next.status,
                    httpVersion: nil,
                    headerFields: headers
                ) ?? URLResponse()
            return (Data(next.body.utf8), response)
        }
    }
}

private struct ArchiveFixture {
    let media = MediaFolder(
        dataDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-archive-tests-\(UUID().uuidString)")
    )

    func write(_ text: String) throws -> String {
        let path = media.newRelativePath(kind: .video, date: Date(), fileExtension: "mov")
        let url = try media.url(for: path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(text.utf8).write(to: url)
        return path
    }

    func archiver(_ drive: ScriptedDrive) -> MediaArchiver {
        MediaArchiver(
            drive: DriveClient(transport: drive, accessToken: { "t" }),
            mediaFolder: media
        )
    }
}

@Test func archivingUploadsOnlyFilesThatAreNotOnDriveYet() async throws {
    let fixture = ArchiveFixture()
    let old = try fixture.write("already up")
    let new = try fixture.write("12345")
    let md5 = try DriveClient.md5(of: try fixture.media.url(for: new))
    let drive = ScriptedDrive([
        (200, nil, #"{"files":[{"id":"a","name":"\#(old)"}]}"#),
        (200, "https://www.googleapis.com/upload/drive/v3/files?upload_id=1", ""),
        (200, nil, #"{"id":"b","name":"\#(new)","size":"5","md5Checksum":"\#(md5)"}"#),
    ])

    let report = await fixture.archiver(drive).archive([old, new])

    #expect(report == ArchiveReport(uploaded: [new], alreadyThere: [old], errors: []))
    #expect(drive.calls == ["GET", "POST", "PUT"])
}

@Test func archivingStopsWhenDriveNeedsSignInAgain() async throws {
    let fixture = ArchiveFixture()
    let file = try fixture.write("12345")
    let drive = ScriptedDrive([(401, nil, "")])

    let report = await fixture.archiver(drive).archive([file])

    #expect(report.uploaded.isEmpty)
    #expect(report.errors == [DriveError.signedOut.description])
    #expect(drive.calls == ["GET"])
}

@Test func archivingStopsAtTheFirstUploadWhenDriveIsFull() async throws {
    let fixture = ArchiveFixture()
    let files = [try fixture.write("one"), try fixture.write("two")]
    let full = #"{"error":{"errors":[{"reason":"storageQuotaExceeded"}]}}"#
    let drive = ScriptedDrive([(200, nil, #"{"files":[]}"#), (403, nil, full)])

    let report = await fixture.archiver(drive).archive(files)

    #expect(report.uploaded.isEmpty)
    #expect(report.errors == [DriveError.driveFull.description])
    #expect(drive.calls == ["GET", "POST"])
}

@Test func onlyEncryptedMediaFilesAreUploaded() async {
    let fixture = ArchiveFixture()
    let drive = ScriptedDrive([(200, nil, #"{"files":[]}"#)])

    let report = await fixture.archiver(drive).archive(["media/video/day/plain.mov"])

    #expect(report.uploaded.isEmpty)
    #expect(report.errors == ["media/video/day/plain.mov: not an encrypted media file"])
    #expect(drive.calls == ["GET"])
}

@Test func theFilesToArchiveAreTheOnesTheRetentionRunWouldDelete() {
    let policy = RetentionPolicy(videoDays: 7, audioDays: 30)
    let day = Date(timeIntervalSince1970: 1_800_000_000)
    let video = VideoSegment(
        displayID: 1,
        file: "media/video/a",
        startedAt: day,
        endedAt: day,
        bytes: 1,
        width: 1,
        height: 1
    )
    let audio = AudioSegment(
        stream: .mic,
        file: "media/audio/b",
        startedAt: day,
        endedAt: day,
        bytes: 1
    )
    var report = RetentionReport(policy: policy, dryRun: true, videoSegments: [video])
    var budget = BudgetReport(budget: 1, before: 2, after: 1, deletesOldText: false)
    budget.audioSegments = [audio]
    report.budget = budget

    #expect(MediaArchiver.files(goingIn: report) == ["media/video/a", "media/audio/b"])
}

private struct ArchivingRetentionFixture {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-archiving-retention-\(UUID().uuidString)")
    let database: RecallDatabase
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let file: String

    init() throws {
        database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        let files = try EncryptedFileStore(
            dataDirectory: folder,
            key: DatabaseKey.random(),
            playbackFolder: folder.appendingPathComponent("playback")
        )
        let start = now.addingTimeInterval(-20 * 24 * 60 * 60)
        file = try files.write(
            Data("v".utf8),
            kind: .video,
            startedAt: start,
            fileExtension: "mov"
        )
        _ = try database.video.insertSegment(
            VideoSegment(
                displayID: 1,
                file: file,
                startedAt: start,
                endedAt: start.addingTimeInterval(60),
                bytes: 1,
                width: 2,
                height: 2
            )
        )
    }

    var media: MediaFolder { MediaFolder(dataDirectory: folder) }

    var job: RetentionJob {
        RetentionJob(
            database: database,
            mediaFolder: media,
            policy: RetentionPolicy(videoDays: 14, audioDays: 30)
        )
    }

    func archiver(_ drive: ScriptedDrive) -> MediaArchiver {
        MediaArchiver(
            drive: DriveClient(transport: drive, accessToken: { "t" }),
            mediaFolder: media
        )
    }

    var fileExists: Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(file).path)
    }
}

@Test func oldMediaIsDeletedOnlyAfterItIsOnDrive() async throws {
    let fixture = try ArchivingRetentionFixture()
    let url = try fixture.media.url(for: fixture.file)
    let size = try Data(contentsOf: url).count
    let md5 = try DriveClient.md5(of: url)
    let drive = ScriptedDrive([
        (200, nil, #"{"files":[]}"#),
        (200, "https://www.googleapis.com/upload/drive/v3/files?upload_id=1", ""),
        (200, nil, #"{"id":"b","name":"x","size":"\#(size)","md5Checksum":"\#(md5)"}"#),
    ])

    let result = try await fixture.archiver(drive).runRetention(fixture.job, now: fixture.now)

    #expect(result.archive.uploaded == [fixture.file])
    #expect(result.retention?.videoSegments.count == 1)
    #expect(!fixture.fileExists)
}

@Test func oldMediaStaysWhenDriveCannotTakeIt() async throws {
    let fixture = try ArchivingRetentionFixture()
    let drive = ScriptedDrive([(500, nil, "")])

    let result = try await fixture.archiver(drive).runRetention(fixture.job, now: fixture.now)

    #expect(!result.archive.errors.isEmpty)
    #expect(result.retention == nil)
    #expect(fixture.fileExists)
    #expect(try fixture.database.video.segments(from: .distantPast, to: fixture.now).count == 1)
}

private func session(refreshToken: String?, _ drive: ScriptedDrive) -> DriveSession {
    DriveSession(
        client: GoogleClient(id: "id", secret: "secret"),
        vault: TokenVault(read: { refreshToken }, save: { _ in }, remove: {}),
        transport: drive
    )
}

@Test func retentionDeletesWithoutDriveWhenSignedOut() async throws {
    let fixture = try ArchivingRetentionFixture()
    let drive = ScriptedDrive([])

    let outcome = try await RetentionOutcome.run(
        fixture.job,
        drive: session(refreshToken: nil, drive),
        mediaFolder: fixture.media,
        transport: drive,
        now: fixture.now
    )

    #expect(outcome.archive == nil)
    #expect(outcome.retention?.videoSegments.count == 1)
    #expect(outcome.summary == outcome.retention?.summary)
    #expect(!fixture.fileExists)
    #expect(drive.calls.isEmpty)
}

@Test func retentionArchivesFirstWhenSignedIn() async throws {
    let fixture = try ArchivingRetentionFixture()
    let drive = ScriptedDrive([
        (200, nil, #"{"access_token":"a","expires_in":3600}"#),
        (500, nil, ""),
    ])

    let outcome = try await RetentionOutcome.run(
        fixture.job,
        drive: session(refreshToken: "r", drive),
        mediaFolder: fixture.media,
        transport: drive,
        now: fixture.now
    )

    #expect(outcome.archive?.errors.isEmpty == false)
    #expect(outcome.retention == nil)
    #expect(outcome.summary == outcome.archive?.summary)
    #expect(fixture.fileExists)
    #expect(drive.calls == ["POST", "GET"])
}
