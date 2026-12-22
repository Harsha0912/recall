import CryptoKit
import Foundation

public struct DriveClient: Sendable {
    public typealias TokenSource = @Sendable () async throws -> String

    static let host = "www.googleapis.com"
    static let filesPath = "/drive/v3/files"
    static let uploadPath = "/upload/drive/v3/files"
    static let appFolder = "appDataFolder"
    static let fileFields = "id,name,size,md5Checksum"

    let transport: any DriveTransport
    let accessToken: TokenSource

    public init(
        transport: any DriveTransport = SessionTransport(),
        accessToken: @escaping TokenSource
    ) {
        self.transport = transport
        self.accessToken = accessToken
    }

    public func upload(_ file: URL, name: String) async throws -> DriveFile {
        let size = Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        let md5 = try Self.md5(of: file)
        var start = try await request(
            "POST",
            Self.uploadPath,
            ["uploadType": "resumable", "fields": Self.fileFields]
        )
        start.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        start.setValue("application/octet-stream", forHTTPHeaderField: "X-Upload-Content-Type")
        start.setValue(String(size), forHTTPHeaderField: "X-Upload-Content-Length")
        start.httpBody = try JSONSerialization.data(
            withJSONObject: ["name": name, "parents": [Self.appFolder]],
            options: [.sortedKeys]
        )
        let (_, started) = try await send(start)
        guard let address = started.value(forHTTPHeaderField: "Location"),
            let session = URL(string: address)
        else { throw DriveError.noUploadAddress }
        var put = URLRequest(url: session)
        put.httpMethod = "PUT"
        put.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        put.setValue(
            start.value(forHTTPHeaderField: "Authorization"),
            forHTTPHeaderField: "Authorization"
        )
        let (body, response) = try await transport.upload(for: put, fromFile: file)
        try Self.check(body, response)
        let uploaded = try JSONDecoder().decode(DriveFile.self, from: body)
        guard uploaded.size == size, uploaded.md5Checksum == md5 else {
            try? await delete(id: uploaded.id)
            throw DriveError.uploadMismatch(name: name)
        }
        return uploaded
    }

    public func list() async throws -> [DriveFile] {
        var files: [DriveFile] = []
        var pageToken: String?
        repeat {
            var query = [
                "spaces": Self.appFolder,
                "pageSize": "1000",
                "fields": "nextPageToken,incompleteSearch,files(\(Self.fileFields))",
            ]
            query["pageToken"] = pageToken
            let (body, _) = try await send(try await request("GET", Self.filesPath, query))
            let page = try JSONDecoder().decode(Page.self, from: body)
            guard page.incompleteSearch != true else { throw DriveError.incompleteListing }
            files += page.files
            pageToken = page.nextPageToken
        } while pageToken != nil
        return files
    }

    public func download(_ file: DriveFile, to destination: URL) async throws {
        let call = try await request("GET", Self.filesPath + "/" + file.id, ["alt": "media"])
        let (downloaded, response) = try await transport.download(for: call)
        defer { try? FileManager.default.removeItem(at: downloaded) }
        let partial = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).partial")
        defer { try? FileManager.default.removeItem(at: partial) }
        try FileManager.default.moveItem(at: downloaded, to: partial)
        try Self.check(Data(), response)
        let size = try partial.resourceValues(forKeys: [.fileSizeKey]).fileSize.map { Int64($0) }
        guard size == file.size, try Self.md5(of: partial) == file.md5Checksum else {
            throw DriveError.downloadMismatch(name: file.name)
        }
        try FileManager.default.moveItem(at: partial, to: destination)
    }

    public func delete(id: String) async throws {
        guard !id.isEmpty, id != ".", id != "..", !id.contains("/"),
            id.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
        else { throw DriveError.invalidFileID }
        let call = try await request("DELETE", Self.filesPath + "/" + id, [:])
        let (body, response) = try await transport.data(for: call)
        if (response as? HTTPURLResponse)?.statusCode == 404 { return }
        try Self.check(body, response)
    }

    private struct Page: Decodable {
        var files: [DriveFile]
        var nextPageToken: String?
        var incompleteSearch: Bool?
    }

    private func request(_ method: String, _ path: String, _ query: [String: String])
        async throws -> URLRequest
    {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = Self.host
        parts.path = path
        if !query.isEmpty {
            parts.queryItems = query.sorted { $0.key < $1.key }.map {
                URLQueryItem(name: $0.key, value: $0.value)
            }
        }
        guard let url = parts.url else { throw DriveError.badAddress(path) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        return request
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (body, response) = try await transport.data(for: request)
        try Self.check(body, response)
        guard let http = response as? HTTPURLResponse else { throw DriveError.notHTTP }
        return (body, http)
    }

    static func check(_ body: Data, _ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw DriveError.notHTTP }
        switch http.statusCode {
        case 200..<300:
            return
        case 401:
            throw DriveError.signedOut
        case 403 where String(decoding: body, as: UTF8.self).contains("storageQuotaExceeded"):
            throw DriveError.driveFull
        default:
            throw DriveError.http(status: http.statusCode)
        }
    }

    public static func md5(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = Insecure.MD5()
        while try autoreleasepool(invoking: {
            guard let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty else {
                return false
            }
            hash.update(data: chunk)
            return true
        }) {}
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
