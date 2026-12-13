import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallDrive
@testable import RecallKit

final class ScriptedDrive: DriveTransport, @unchecked Sendable {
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

    func download(for request: URLRequest) async throws -> (URL, URLResponse) {
        let (body, response) = answer(request)
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-download-\(UUID().uuidString)")
        try body.write(to: file)
        return (file, response)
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
    let oldMD5 = try DriveClient.md5(of: try fixture.media.url(for: old))
    let listed = #"{"id":"a","name":"\#(old)","size":"10","md5Checksum":"\#(oldMD5)"}"#
    let drive = ScriptedDrive([
        (200, nil, #"{"files":[\#(listed)]}"#),
        (200, "https://www.googleapis.com/upload/drive/v3/files?upload_id=1", ""),
        (200, nil, #"{"id":"b","name":"\#(new)","size":"5","md5Checksum":"\#(md5)"}"#),
    ])

    let report = await fixture.archiver(drive).archive([old, new])

    #expect(report == ArchiveReport(uploaded: [new], alreadyThere: [old], errors: []))
    #expect(drive.calls == ["GET", "POST", "PUT"])
}

@Test func aCopyOnDriveThatDoesNotMatchIsNotTrusted() async throws {
    let fixture = ArchiveFixture()
    let file = try fixture.write("on this mac")
    let listed = #"{"id":"a","name":"\#(file)","size":"11","md5Checksum":"0"}"#
    let drive = ScriptedDrive([(200, nil, #"{"files":[\#(listed)]}"#)])

    let report = await fixture.archiver(drive).archive([file])

    #expect(report.alreadyThere.isEmpty)
    #expect(report.errors == ["\(file): the copy on Google Drive does not match"])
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

    func copy(id: String = "a", name: String? = nil) throws -> String {
        let url = try media.url(for: file)
        let size = try Data(contentsOf: url).count
        let md5 = try DriveClient.md5(of: url)
        let name = name ?? file
        return #"{"id":"\#(id)","name":"\#(name)","size":"\#(size)","md5Checksum":"\#(md5)"}"#
    }

    func emptyTheFile() throws {
        try Data().write(to: try media.url(for: file))
    }

    func offload(_ answers: [(status: Int, location: String?, body: String)]) async throws
        -> ArchiveReport
    {
        try await archiver(ScriptedDrive(answers)).offload(job, now: now).archive
    }

    func offloadAfterUploading(_ uploaded: String) async throws -> ArchiveReport {
        try await offload([
            (200, nil, #"{"files":[]}"#),
            (200, "https://www.googleapis.com/upload/drive/v3/files?upload_id=1", ""),
            (200, nil, uploaded),
        ])
    }
}

@Test func oldMediaLeavesThisMacOnlyOnceItIsOnDriveAndStaysListed() async throws {
    let fixture = try ArchivingRetentionFixture()
    let drive = ScriptedDrive([
        (200, nil, #"{"files":[]}"#),
        (200, "https://www.googleapis.com/upload/drive/v3/files?upload_id=1", ""),
        (200, nil, try fixture.copy(id: "b")),
    ])

    let result = try await fixture.archiver(drive).offload(fixture.job, now: fixture.now)

    #expect(result.archive.uploaded == [fixture.file])
    #expect(result.archive.offloaded == [fixture.file])
    #expect(result.retention.videoSegments.isEmpty)
    #expect(!fixture.fileExists)
    #expect(try fixture.database.video.segments(from: .distantPast, to: fixture.now).count == 1)

    let again = try await fixture.archiver(ScriptedDrive([])).offload(fixture.job, now: fixture.now)
    #expect(again.archive == ArchiveReport())
}

@Test func oldMediaStaysWhenDriveCannotTakeIt() async throws {
    let fixture = try ArchivingRetentionFixture()
    let drive = ScriptedDrive([(500, nil, "")])

    let result = try await fixture.archiver(drive).offload(fixture.job, now: fixture.now)

    #expect(!result.archive.errors.isEmpty)
    #expect(result.archive.offloaded.isEmpty)
    #expect(fixture.fileExists)
    #expect(try fixture.database.video.segments(from: .distantPast, to: fixture.now).count == 1)
}

@Test func backingUpCopiesFinishedRecordingsAndKeepsThemOnThisMac() async throws {
    let fixture = try ArchivingRetentionFixture()
    let drive = ScriptedDrive([
        (200, nil, #"{"files":[]}"#),
        (200, "https://www.googleapis.com/upload/drive/v3/files?upload_id=1", ""),
        (200, nil, try fixture.copy(id: "b")),
    ])

    let report = try await fixture.archiver(drive)
        .backUp(fixture.database, finishedBefore: fixture.now)

    #expect(report.uploaded == [fixture.file])
    #expect(report.offloaded.isEmpty)
    #expect(fixture.fileExists)
}

@Test func backingUpSkipsCopiesAlreadyOnDriveAndRecordingsStillGoing() async throws {
    let fixture = try ArchivingRetentionFixture()
    let size = try Data(contentsOf: try fixture.media.url(for: fixture.file)).count
    let listed = #"{"id":"a","name":"\#(fixture.file)","size":"\#(size)","md5Checksum":"0"}"#
    let drive = ScriptedDrive([(200, nil, #"{"files":[\#(listed)]}"#)])
    let started = fixture.now.addingTimeInterval(-20 * 24 * 60 * 60)

    let report = try await fixture.archiver(drive)
        .backUp(fixture.database, finishedBefore: fixture.now)
    let early = try await fixture.archiver(ScriptedDrive([]))
        .backUp(fixture.database, finishedBefore: started.addingTimeInterval(30))

    #expect(report.alreadyThere == [fixture.file])
    #expect(drive.calls == ["GET"])
    #expect(early == ArchiveReport())
}

@Test func backingUpDeletesCopiesOfRecordingsDeletedWhileDriveIsOn() async throws {
    let fixture = try ArchivingRetentionFixture()
    try GoogleDriveSwitch.set(true, in: fixture.folder)
    let deleter = RecentDeleter(database: fixture.database, mediaFolder: fixture.media)
    _ = try deleter.delete(from: .distantPast, to: .distantFuture)
    let listed = #"{"id":"a","name":"\#(fixture.file)","size":"1","md5Checksum":"0"}"#
    let drive = ScriptedDrive([(200, nil, #"{"files":[\#(listed)]}"#), (204, nil, "")])

    let report = try await fixture.archiver(drive)
        .backUp(fixture.database, finishedBefore: fixture.now)

    #expect(report.forgotten == [fixture.file])
    #expect(drive.calls == ["GET", "DELETE"])
    #expect(DriveForgetList.pending(in: fixture.folder).isEmpty)
}

@Test func backingUpKeepsANameToForgetUntilItsCopyIsGone() async throws {
    let fixture = try ArchivingRetentionFixture()
    try DriveForgetList.add([fixture.file], in: fixture.folder)
    let listed = #"{"id":"a","name":"\#(fixture.file)","size":"1","md5Checksum":"0"}"#
    let drive = ScriptedDrive([(200, nil, #"{"files":[\#(listed)]}"#), (500, nil, "")])

    let report = try await fixture.archiver(drive)
        .backUp(fixture.database, finishedBefore: fixture.now)

    #expect(report.forgotten.isEmpty)
    #expect(report.uploaded.isEmpty)
    #expect(DriveForgetList.pending(in: fixture.folder) == [fixture.file])
}

@Test func offloadKeepsTheFileWhenOnePageListsTwoCopies() async throws {
    let fixture = try ArchivingRetentionFixture()
    let first = try fixture.copy(id: "a")
    let second = try fixture.copy(id: "b")

    let report = try await fixture.offload([(200, nil, #"{"files":[\#(first),\#(second)]}"#)])

    #expect(report.offloaded.isEmpty)
    #expect(report.errors == ["\(fixture.file): Google Drive has more than one copy"])
    #expect(fixture.fileExists)
}

@Test func offloadKeepsTheFileWhenTwoPagesListACopyEach() async throws {
    let fixture = try ArchivingRetentionFixture()
    let first = try fixture.copy(id: "a")
    let second = try fixture.copy(id: "b")

    let report = try await fixture.offload([
        (200, nil, #"{"files":[\#(first)],"nextPageToken":"p2"}"#),
        (200, nil, #"{"files":[\#(second)]}"#),
    ])

    #expect(report.offloaded.isEmpty)
    #expect(report.errors == ["\(fixture.file): Google Drive has more than one copy"])
    #expect(fixture.fileExists)
}

@Test func offloadKeepsTheFileWhenTheListedCopyHasNoID() async throws {
    let fixture = try ArchivingRetentionFixture()
    let copy = try fixture.copy(id: "")

    let report = try await fixture.offload([(200, nil, #"{"files":[\#(copy)]}"#)])

    #expect(report.offloaded.isEmpty)
    #expect(report.errors == ["\(fixture.file): the copy on Google Drive does not match"])
    #expect(fixture.fileExists)
}

@Test func offloadKeepsTheFileWhenTheListedCopyIsEmpty() async throws {
    let fixture = try ArchivingRetentionFixture()
    try fixture.emptyTheFile()
    let copy = try fixture.copy()

    let report = try await fixture.offload([(200, nil, #"{"files":[\#(copy)]}"#)])

    #expect(report.offloaded.isEmpty)
    #expect(report.errors == ["\(fixture.file): the copy on Google Drive does not match"])
    #expect(fixture.fileExists)
}

@Test func offloadKeepsTheFileWhenTheUploadedCopyHasNoID() async throws {
    let fixture = try ArchivingRetentionFixture()
    let uploaded = try fixture.copy(id: "")

    let report = try await fixture.offloadAfterUploading(uploaded)

    #expect(report.offloaded.isEmpty)
    #expect(report.errors == ["\(fixture.file): \(DriveError.uploadMismatch(name: fixture.file))"])
    #expect(fixture.fileExists)
}

@Test func offloadKeepsTheFileWhenTheUploadedCopyHasAnotherName() async throws {
    let fixture = try ArchivingRetentionFixture()
    let uploaded = try fixture.copy(name: "x")

    let report = try await fixture.offloadAfterUploading(uploaded)

    #expect(report.offloaded.isEmpty)
    #expect(report.errors == ["\(fixture.file): \(DriveError.uploadMismatch(name: fixture.file))"])
    #expect(fixture.fileExists)
}

@Test func offloadKeepsTheFileWhenTheUploadedCopyIsEmpty() async throws {
    let fixture = try ArchivingRetentionFixture()
    try fixture.emptyTheFile()
    let uploaded = try fixture.copy()

    let report = try await fixture.offloadAfterUploading(uploaded)

    #expect(report.offloaded.isEmpty)
    #expect(report.errors == ["\(fixture.file): \(DriveError.uploadMismatch(name: fixture.file))"])
    #expect(fixture.fileExists)
}
