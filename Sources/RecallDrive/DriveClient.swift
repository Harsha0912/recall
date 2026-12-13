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
        try Task.checkCancellation()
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
            let session = URL(string: address),
            session.scheme == "https", session.host == Self.host,
            session.user == nil, session.password == nil,
            session.port == nil || session.port == 443,
            session.path == Self.uploadPath
        else { throw DriveError.noUploadAddress }
        var put = URLRequest(url: session)
        put.httpMethod = "PUT"
        put.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        put.setValue(
            start.value(forHTTPHeaderField: "Authorization"),
            forHTTPHeaderField: "Authorization"
        )
        try Task.checkCancellation()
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
            try Task.checkCancellation()
            var query = [
                "spaces": Self.appFolder,
                "q": "trashed = false",
                "pageSize": "1000",
                "fields": "nextPageToken,files(\(Self.fileFields))",
            ]
            query["pageToken"] = pageToken
            let (body, _) = try await send(try await request("GET", Self.filesPath, query))
            let page = try JSONDecoder().decode(Page.self, from: body)
            files += page.files
            pageToken = page.nextPageToken
        } while pageToken != nil
        return files
    }

    public func accountID() async throws -> String {
        struct About: Decodable {
            struct User: Decodable { var permissionId: String }
            var user: User
        }
        let call = try await request("GET", "/drive/v3/about", ["fields": "user(permissionId)"])
        let (body, _) = try await send(call)
        let value = try JSONDecoder().decode(About.self, from: body).user.permissionId
        guard !value.isEmpty else { throw DriveError.signedOut }
        return value
    }

    public func download(id: String) async throws -> Data {
        let call = try await request("GET", try Self.filePath(id), ["alt": "media"])
        return try await send(call).0
    }

    private static func filePath(_ id: String) throws -> String {
        guard !id.isEmpty, id.utf8.count <= 512,
            id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { throw DriveError.badAddress("file") }
        return Self.filesPath + "/" + id
    }

    public func delete(id: String) async throws {
        let call = try await request("DELETE", try Self.filePath(id), [:])
        let (body, response) = try await transport.data(for: call)
        if (response as? HTTPURLResponse)?.statusCode == 404 { return }
        try Self.check(body, response)
    }

    private struct Page: Decodable {
        var files: [DriveFile]
        var nextPageToken: String?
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
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
