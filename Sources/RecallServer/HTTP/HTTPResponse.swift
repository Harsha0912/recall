import Foundation

/// One HTTP response, turned into bytes with `serialized()`.
public struct HTTPResponse: Equatable, Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    /// A JSON response. Encoding our own result types cannot fail in
    /// practice, so a failure becomes a plain 500 instead of a crash.
    public static func json(_ value: some Encodable, status: Int = 200) -> HTTPResponse {
        guard let body = try? ServerJSON.encoder.encode(value) else {
            return HTTPResponse(status: 500, body: Data("{}".utf8))
        }
        return HTTPResponse(
            status: status,
            headers: ["Content-Type": "application/json; charset=utf-8"],
            body: body
        )
    }

    /// The error shape every endpoint uses: `{"error": {"code", "message"}}`.
    public static func error(_ error: APIError) -> HTTPResponse {
        var response = json(ErrorBody(error: error), status: error.status)
        if error.status == 401 {
            response.headers["WWW-Authenticate"] = "Bearer"
        }
        return response
    }

    /// The bytes to send. Every response closes the connection, so a client
    /// never has to guess where one response ends and the next begins.
    func serialized() -> Data {
        var lines = ["HTTP/1.1 \(status) \(Self.reason(for: status))"]
        var all = headers
        all["Content-Length"] = "\(body.count)"
        all["Connection"] = "close"
        all["Cache-Control"] = "no-store"
        all["X-Content-Type-Options"] = "nosniff"
        for name in all.keys.sorted() {
            lines.append("\(name): \(all[name] ?? "")")
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8) + body
    }

    private static func reason(for status: Int) -> String {
        switch status {
        case 200: "OK"
        case 202: "Accepted"
        case 204: "No Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 408: "Request Timeout"
        case 413: "Content Too Large"
        case 431: "Request Header Fields Too Large"
        case 503: "Service Unavailable"
        default: "Error"
        }
    }

    private struct ErrorBody: Encodable {
        var error: APIError
    }
}
