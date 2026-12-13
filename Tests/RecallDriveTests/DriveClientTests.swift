import Foundation
import Testing

@testable import RecallDrive

private final class FakeDrive: DriveTransport, @unchecked Sendable {
    struct Answer {
        var status: Int
        var headers: [String: String] = [:]
        var body = ""
    }

    private let lock = NSLock()
    private var answers: [Answer]
    private var requests: [URLRequest] = []
    private var files: [URL] = []

    init(_ answers: [Answer]) {
        self.answers = answers
    }

    var recorded: [URLRequest] { lock.withLock { requests } }
    var uploadedFiles: [URL] { lock.withLock { files } }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        answer(request, file: nil)
    }

    func upload(for request: URLRequest, fromFile file: URL) async throws
        -> (Data, URLResponse)
    {
        answer(request, file: file)
    }

    private func answer(_ request: URLRequest, file: URL?) -> (Data, URLResponse) {
        lock.withLock {
            requests.append(request)
            if let file { files.append(file) }
            let next = answers.isEmpty ? Answer(status: 500) : answers.removeFirst()
            let url = request.url ?? URL(fileURLWithPath: "/")
            let response =
                HTTPURLResponse(
                    url: url,
                    statusCode: next.status,
                    httpVersion: nil,
                    headerFields: next.headers
                ) ?? URLResponse()
            return (Data(next.body.utf8), response)
        }
    }
}

private func client(_ drive: FakeDrive) -> DriveClient {
    DriveClient(transport: drive, accessToken: { "token-1" })
}

private func temporaryFile(_ text: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-drive-\(UUID().uuidString).enc")
    try Data(text.utf8).write(to: url)
    return url
}

private let sessionAddress = "https://www.googleapis.com/upload/drive/v3/files?upload_id=abc"

@Test func anUploadGoesToTheAppFolderAndIsCheckedAgainstTheFile() async throws {
    let file = try temporaryFile("encrypted bytes")
    defer { try? FileManager.default.removeItem(at: file) }
    let md5 = try DriveClient.md5(of: file)
    let drive = FakeDrive([
        .init(status: 200, headers: ["Location": sessionAddress]),
        .init(
            status: 200,
            body: #"{"id":"f1","name":"a.mov.enc","size":"15","md5Checksum":"\#(md5)"}"#
        ),
    ])

    let uploaded = try await client(drive).upload(file, name: "a.mov.enc")

    #expect(uploaded == DriveFile(id: "f1", name: "a.mov.enc", size: 15, md5Checksum: md5))
    let requests = drive.recorded
    #expect(requests.map(\.httpMethod) == ["POST", "PUT"])
    #expect(requests[0].url?.query?.contains("uploadType=resumable") == true)
    #expect(requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer token-1")
    #expect(requests[0].value(forHTTPHeaderField: "X-Upload-Content-Length") == "15")
    #expect(
        String(decoding: requests[0].httpBody ?? Data(), as: UTF8.self)
            == #"{"name":"a.mov.enc","parents":["appDataFolder"]}"#
    )
    #expect(requests[1].url?.absoluteString == sessionAddress)
    #expect(drive.uploadedFiles == [file])
}

@Test func anUploadThatDoesNotMatchTheFileIsDeletedAndFails() async throws {
    let file = try temporaryFile("encrypted bytes")
    defer { try? FileManager.default.removeItem(at: file) }
    let drive = FakeDrive([
        .init(status: 200, headers: ["Location": sessionAddress]),
        .init(
            status: 200,
            body: #"{"id":"f1","name":"a.mov.enc","size":"15","md5Checksum":"0000"}"#
        ),
        .init(status: 204),
    ])

    await #expect(throws: DriveError.uploadMismatch(name: "a.mov.enc")) {
        try await client(drive).upload(file, name: "a.mov.enc")
    }
    let last = drive.recorded.last
    #expect(last?.httpMethod == "DELETE")
    #expect(last?.url?.path == "/drive/v3/files/f1")
}

private func reason(_ text: String) -> String {
    #"{"error":{"errors":[{"reason":"\#(text)"}]}}"#
}

@Test(arguments: [
    (401, "", DriveError.signedOut),
    (403, reason("storageQuotaExceeded"), DriveError.driveFull),
    (403, reason("userRateLimitExceeded"), DriveError.http(status: 403)),
    (500, "", DriveError.http(status: 500)),
])
func driveRefusalsBecomeClearErrors(status: Int, body: String, expected: DriveError) async {
    let drive = FakeDrive([.init(status: status, body: body)])

    await #expect(throws: expected) {
        try await client(drive).list()
    }
}

@Test func listingFollowsEveryPage() async throws {
    let drive = FakeDrive([
        .init(status: 200, body: #"{"files":[{"id":"a","name":"1"}],"nextPageToken":"p2"}"#),
        .init(status: 200, body: #"{"files":[{"id":"b","name":"2","size":"9"}]}"#),
    ])

    let files = try await client(drive).list()

    #expect(files == [DriveFile(id: "a", name: "1"), DriveFile(id: "b", name: "2", size: 9)])
    let queries = drive.recorded.map { $0.url?.query ?? "" }
    #expect(queries.allSatisfy { $0.contains("spaces=appDataFolder") })
    #expect(!queries[0].contains("pageToken") && queries[1].contains("pageToken=p2"))
}

@Test func deletingAFileThatIsAlreadyGoneSucceeds() async throws {
    let drive = FakeDrive([.init(status: 404)])

    try await client(drive).delete(id: "gone")

    #expect(drive.recorded.map(\.httpMethod) == ["DELETE"])
}

@Test func driveReadsOnlyAnOpaqueAccountNumberAndDownloadsTheExactFile() async throws {
    let drive = FakeDrive([
        .init(status: 200, body: #"{"user":{"permissionId":"opaque"}}"#),
        .init(status: 200, body: "encrypted"),
    ])
    let api = client(drive)
    #expect(try await api.accountID() == "opaque")
    #expect(try await api.download(id: "abc-42_Z") == Data("encrypted".utf8))
    #expect(drive.recorded.first?.url?.path == "/drive/v3/about")
    #expect(drive.recorded.last?.url?.path == "/drive/v3/files/abc-42_Z")
    #expect(drive.recorded.last?.url?.query == "alt=media")
    await #expect(throws: DriveError.badAddress("file")) {
        _ = try await api.download(id: "../other")
    }
    #expect(drive.recorded.count == 2)
}

@Test func driveNeverForwardsTheTokenOrRecordingToAnotherUploadHost() async throws {
    let file = try temporaryFile("encrypted")
    defer { try? FileManager.default.removeItem(at: file) }
    for address in [
        "https://example.org/upload/drive/v3/files",
        "http://www.googleapis.com/upload/drive/v3/files",
    ] {
        let drive = FakeDrive([.init(status: 200, headers: ["Location": address])])
        await #expect(throws: DriveError.noUploadAddress) {
            _ = try await client(drive).upload(file, name: "demo.enc")
        }
        #expect(drive.uploadedFiles.isEmpty)
        #expect(drive.recorded.count == 1)
    }
}
