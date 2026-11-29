import Foundation

/// Reads an HTTP/1.1 request out of the bytes received so far.
///
/// This is a deliberately small parser. It only understands what curl, URLSession
/// and MCP clients send to a local API: one request per connection, a body
/// sized by `Content-Length`, and no chunked encoding. Anything else is
/// rejected instead of guessed at, which keeps the code short and safe.
enum HTTPRequestParser {
    /// The most header bytes we wait for. Real requests here are under 1 KiB.
    static let maxHeaderBytes = 16 * 1_024
    /// The largest body we accept. Control and MCP bodies are tiny.
    static let maxBodyBytes = 64 * 1_024

    enum Result: Equatable {
        /// More bytes are needed.
        case incomplete
        case complete(HTTPRequest)
        /// The bytes are not a request we accept. The text says why.
        case invalid(status: Int, reason: String)
    }

    /// Headers that must not appear twice. Two `Host` or two `Content-Length`
    /// headers are a classic way to confuse a server about what was sent.
    private static let singleHeaders: Set<String> = [
        "host", "authorization", "origin", "content-length",
    ]

    static func parse(_ buffer: Data) -> Result {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerEnd = buffer.range(of: separator) else {
            return buffer.count > maxHeaderBytes
                ? .invalid(status: 431, reason: "The request headers are too large.")
                : .incomplete
        }
        guard headerEnd.lowerBound <= maxHeaderBytes else {
            return .invalid(status: 431, reason: "The request headers are too large.")
        }
        guard let headerText = String(data: buffer[..<headerEnd.lowerBound], encoding: .utf8)
        else {
            return .invalid(status: 400, reason: "The request headers are not UTF-8.")
        }
        var lines = headerText.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst()

        let headers: [String: String]
        switch parseHeaders(lines) {
        case .success(let parsed): headers = parsed
        case .failure(let reason): return .invalid(status: 400, reason: reason.message)
        }
        if headers["transfer-encoding"] != nil {
            return .invalid(status: 400, reason: "Chunked bodies are not supported.")
        }
        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard length >= 0 else {
            return .invalid(status: 400, reason: "Content-Length is not a number.")
        }
        guard length <= maxBodyBytes else {
            return .invalid(status: 413, reason: "The body is larger than 64 KiB.")
        }
        let bodyStart = headerEnd.upperBound
        guard buffer.count - bodyStart >= length else { return .incomplete }
        let body = buffer.subdata(in: bodyStart..<(bodyStart + length))

        switch parseRequestLine(requestLine) {
        case .success(var request):
            request.headers = headers
            request.body = body
            return .complete(request)
        case .failure(let reason):
            return .invalid(status: 400, reason: reason.message)
        }
    }

    /// Reads `GET /v1/search?q=budget HTTP/1.1`.
    private static func parseRequestLine(_ line: String) -> Swift.Result<HTTPRequest, ParseError> {
        let parts = line.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[2] == "HTTP/1.1" || parts[2] == "HTTP/1.0" else {
            return .failure(ParseError("The request line is not HTTP/1.1."))
        }
        let target = String(parts[1])
        guard target.hasPrefix("/"), let components = URLComponents(string: target) else {
            return .failure(ParseError("The request path is not valid."))
        }
        var query: [String: String] = [:]
        for item in components.percentEncodedQueryItems ?? [] {
            // Forms write a space as "+", so turn it back before decoding.
            let raw = (item.value ?? "").replacingOccurrences(of: "+", with: " ")
            guard let value = raw.removingPercentEncoding,
                let name = item.name.removingPercentEncoding
            else {
                return .failure(ParseError("A query parameter is not valid."))
            }
            guard query[name] == nil else {
                return .failure(ParseError("The query parameter \(name) appears twice."))
            }
            query[name] = value
        }
        let request = HTTPRequest(
            method: String(parts[0]),
            path: components.path,
            query: query
        )
        return .success(request)
    }

    private static func parseHeaders(
        _ lines: [String]
    ) -> Swift.Result<[String: String], ParseError> {
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else {
                return .failure(ParseError("A header line has no colon."))
            }
            let name = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if headers[name] != nil && singleHeaders.contains(name) {
                return .failure(ParseError("The \(name) header appears twice."))
            }
            headers[name] = value
        }
        return .success(headers)
    }

    struct ParseError: Error {
        var message: String
        init(_ message: String) { self.message = message }
    }
}
