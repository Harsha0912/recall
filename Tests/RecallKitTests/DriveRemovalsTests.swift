import Foundation
import RecallDrive
import RecallKit
import RecallStorage
import Testing

private actor RemovalDrive: DriveTransport {
    let listing: String
    let account: String
    var status: Int
    private(set) var deletes: [String] = []

    init(_ listing: String, account: String = "connected", status: Int = 204) {
        self.listing = listing
        self.account = account
        self.status = status
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = try #require(request.url)
        let body: String
        var code = 200
        switch (request.httpMethod, url.lastPathComponent) {
        case ("GET", "about"):
            body = #"{"user":{"permissionId":"\#(account)"}}"#
        case ("GET", "files"):
            body = listing
        case ("DELETE", let id):
            deletes.append(id)
            code = status
            status = 204
            body = ""
        default:
            Issue.record("Unexpected request during removal")
            throw DriveError.notHTTP
        }
        let response = try #require(
            HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)
        )
        return (Data(body.utf8), response)
    }

    func upload(for request: URLRequest, fromFile file: URL) async throws -> (Data, URLResponse) {
        Issue.record("Deleting recordings must not upload files")
        throw DriveError.notHTTP
    }

    func flush(in fixture: RemovalFixture) async throws -> Int {
        try await DriveRemovals.flush(
            drive: DriveClient(transport: self, accessToken: { "token" }),
            directory: fixture.directory,
            accountID: "connected",
            database: fixture.database
        )
    }
}

private struct RemovalFixture {
    let directory: URL
    let path: String
    let report: DeletionReport
    let database: RecallDatabase

    init(enabled: Bool = true) throws {
        let fixture = try ArchiveFixture()
        directory = fixture.media.dataDirectory
        database = try RecallDatabase.open(in: directory, keyStore: InMemoryKeyStore())
        if enabled { try DriveSettings(accountID: "connected").save(in: directory) }
        path = try fixture.write("test")
        let now = Date()
        try database.video.insertSegment(
            VideoSegment(
                displayID: 1,
                file: path,
                startedAt: now.addingTimeInterval(-90),
                endedAt: now,
                bytes: 100,
                width: 2,
                height: 2
            )
        )
        report = try RecentDeleter(database: database, mediaFolder: fixture.media)
            .deleteLast(minutes: 5, now: now)
    }
}

@Test func driveRemovalsRetryOnlyTheExplicitlyDeletedRecording() async throws {
    let fixture = try RemovalFixture()
    #expect(fixture.report.driveRemovalQueued)
    #expect(fixture.report.fileErrors.isEmpty)
    let queue = fixture.directory.appendingPathComponent("drive-removals")
    let batches = try FileManager.default.contentsOfDirectory(
        at: queue,
        includingPropertiesForKeys: nil
    )
    let batch = try #require(batches.first)
    let stored = try String(contentsOf: batch, encoding: .utf8)
    #expect(!stored.contains(fixture.path))
    #expect(!stored.contains("connected"))
    let other = MediaFolder(dataDirectory: fixture.directory).newRelativePath(
        kind: .video,
        date: Date(),
        fileExtension: "mov"
    )
    let drive = RemovalDrive(
        #"{"files":[{"name":"\#(other)","id":"other"},{"name":"\#(fixture.path)","id":"mine"}]}"#,
        status: 503
    )
    await #expect(throws: DriveError.http(status: 503)) {
        try await drive.flush(in: fixture)
    }
    let retried = try await drive.flush(in: fixture)
    #expect(retried == 1)
    let complete = try await drive.flush(in: fixture)
    #expect(complete == 0)
    #expect(await drive.deletes == ["mine", "mine"])
}

@Test func driveRemovalsRejectWrongAccountAndAmbiguousCopies() async throws {
    let fixture = try RemovalFixture()
    let listing = #"{"files":[{"name":"\#(fixture.path)","id":"mine"}]}"#
    let wrong = RemovalDrive(listing, account: "other")
    await #expect(throws: DriveError.signedOut) {
        try await wrong.flush(in: fixture)
    }
    #expect(await wrong.deletes.isEmpty)
    let duplicate = RemovalDrive(
        #"{"files":[{"name":"\#(fixture.path)","id":"a"},{"name":"\#(fixture.path)","id":"b"}]}"#
    )
    await #expect(throws: DriveRemovals.Failure.ambiguousCopy) {
        try await duplicate.flush(in: fixture)
    }
    #expect(await duplicate.deletes.isEmpty)
    let gone = RemovalDrive(listing, status: 404)
    let retried = try await gone.flush(in: fixture)
    #expect(retried == 1)
}

@Test func driveRemovalsAreNeverQueuedWhenSyncIsOff() throws {
    let fixture = try RemovalFixture(enabled: false)
    #expect(!fixture.report.driveRemovalQueued)
    #expect(fixture.report.filesDeleted == 1)
    let queue = fixture.directory.appendingPathComponent("drive-removals")
    #expect(!FileManager.default.fileExists(atPath: queue.path))
}

@Test func driveRemovalsLeaveRolledBackRecordingsOnDrive() async throws {
    let fixture = try ArchiveFixture()
    let directory = fixture.media.dataDirectory
    let database = try RecallDatabase.open(in: directory, keyStore: InMemoryKeyStore())
    try DriveSettings(accountID: "connected").save(in: directory)
    let path = try fixture.write("test")
    let now = Date()
    try database.video.insertSegment(
        VideoSegment(
            displayID: 1,
            file: path,
            startedAt: now.addingTimeInterval(-90),
            endedAt: now,
            bytes: 100,
            width: 2,
            height: 2
        )
    )
    enum Rollback: Error, Equatable { case interrupted }
    #expect(throws: Rollback.interrupted) {
        try database.deleteRecords(from: .distantPast, to: .distantFuture) { records in
            let queued = try DriveRemovals.enqueue(
                records.videoSegments.map(\.file),
                directory: directory
            )
            #expect(queued)
            throw Rollback.interrupted
        }
    }
    let drive = RemovalDrive(#"{"files":[{"name":"\#(path)","id":"mine"}]}"#)
    let count = try await DriveRemovals.flush(
        drive: DriveClient(transport: drive, accessToken: { "token" }),
        directory: directory,
        accountID: "connected",
        database: database
    )
    #expect(count == 0)
    #expect(await drive.deletes.isEmpty)
    try DriveRemovals.finishDisconnect(
        database: database,
        directory: directory,
        accountID: "connected"
    )
}

@Test func driveDisconnectWaitsForPendingRemovals() async throws {
    let fixture = try RemovalFixture()
    func disconnect() throws {
        try DriveRemovals.finishDisconnect(
            database: fixture.database,
            directory: fixture.directory,
            accountID: "connected"
        )
    }
    #expect(throws: DriveRemovals.Failure.pendingRemovals) { try disconnect() }
    #expect(try DriveSettings.load(in: fixture.directory) != nil)
    let drive = RemovalDrive(#"{"files":[{"name":"\#(fixture.path)","id":"mine"}]}"#)
    _ = try await drive.flush(in: fixture)
    try disconnect()
    #expect(try DriveSettings.load(in: fixture.directory) == nil)
}
