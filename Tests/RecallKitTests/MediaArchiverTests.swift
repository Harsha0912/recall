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
    private let download: Data?
    private let cancelOnDownload: Bool

    init(
        _ answers: [(status: Int, location: String?, body: String)],
        download: Data? = nil,
        cancelOnDownload: Bool = false
    ) {
        self.cancelOnDownload = cancelOnDownload
        self.download = download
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
            if next.body == "download", cancelOnDownload {
                withUnsafeCurrentTask { $0?.cancel() }
            }
            let headers = next.location.map { ["Location": $0] } ?? [:]
            let response =
                HTTPURLResponse(
                    url: request.url ?? URL(fileURLWithPath: "/"),
                    statusCode: next.status,
                    httpVersion: nil,
                    headerFields: headers
                ) ?? URLResponse()
            return (next.body == "download" ? download ?? Data() : Data(next.body.utf8), response)
        }
    }
}

struct ArchiveFixture {
    let store: EncryptedFileStore
    var media: MediaFolder { store.folder }

    init() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-archive-tests-\(UUID().uuidString)")
        store = try EncryptedFileStore(dataDirectory: directory, key: DatabaseKey.random())
    }

    func write(_ text: String) throws -> String {
        try store.write(Data(text.utf8), kind: .video, startedAt: Date(), fileExtension: "mov")
    }

    func metadata(_ path: String, id: String) throws -> String {
        let url = try media.url(for: path)
        let size = try Data(contentsOf: url).count
        let md5 = try DriveClient.md5(of: url)
        return #"{"id":"\#(id)","name":"\#(path)","size":"\#(size)","md5Checksum":"\#(md5)"}"#
    }

    func archiver(_ drive: ScriptedDrive) -> MediaArchiver {
        MediaArchiver(
            drive: DriveClient(transport: drive, accessToken: { "t" }),
            store: store
        )
    }
}

@Test func archivingUploadsOnlyFilesThatAreNotOnDriveYet() async throws {
    let fixture = try ArchiveFixture()
    let old = try fixture.write("already up")
    let new = try fixture.write("12345")
    let existing = try fixture.metadata(old, id: "a")
    let drive = ScriptedDrive([
        (200, nil, #"{"files":[\#(existing)]}"#),
        (200, "https://www.googleapis.com/upload/drive/v3/files?upload_id=1", ""),
        (200, nil, try fixture.metadata(new, id: "b")),
    ])

    let report = await fixture.archiver(drive).archive([old, new])

    #expect(report == ArchiveReport(uploaded: [new], alreadyThere: [old], errors: []))
    #expect(drive.calls == ["GET", "POST", "PUT"])
}

@Test func archivingStopsWhenDriveNeedsSignInAgain() async throws {
    let fixture = try ArchiveFixture()
    let file = try fixture.write("12345")
    let drive = ScriptedDrive([(401, nil, "")])

    let report = await fixture.archiver(drive).archive([file])

    #expect(report.uploaded.isEmpty)
    #expect(report.errors == [DriveError.signedOut.description])
    #expect(drive.calls == ["GET"])
}

@Test func archivingStopsAtTheFirstUploadWhenDriveIsFull() async throws {
    let fixture = try ArchiveFixture()
    let files = [try fixture.write("one"), try fixture.write("two")]
    let full = #"{"error":{"errors":[{"reason":"storageQuotaExceeded"}]}}"#
    let drive = ScriptedDrive([(200, nil, #"{"files":[]}"#), (403, nil, full)])

    let report = await fixture.archiver(drive).archive(files)

    #expect(report.uploaded.isEmpty)
    #expect(report.errors == [DriveError.driveFull.description])
    #expect(drive.calls == ["GET", "POST"])
}

@Test func onlyEncryptedMediaFilesAreUploaded() async throws {
    let fixture = try ArchiveFixture()
    let drive = ScriptedDrive([(200, nil, #"{"files":[]}"#)])

    let report = await fixture.archiver(drive).archive(["media/video/day/plain.mov"])

    #expect(report.uploaded.isEmpty)
    #expect(report.errors.count == 1)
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

@Test func archiveRejectsDisguisedPlaintextAndSymbolicLinks() async throws {
    let fixture = try ArchiveFixture()
    let plaintext = try fixture.write("test")
    let url = try fixture.media.url(for: plaintext)
    try Data("plain".utf8).write(to: url)
    let link = fixture.media.newRelativePath(kind: .video, date: Date(), fileExtension: "mp4")
    try FileManager.default.createSymbolicLink(
        at: fixture.media.url(for: link),
        withDestinationURL: url
    )
    let drive = ScriptedDrive([(200, nil, #"{"files":[]}"#)])
    let report = await fixture.archiver(drive).archive([plaintext, link, "media/random.enc"])
    #expect(report.errors.count == 3)
    #expect(drive.calls == ["GET"])
}
