import Foundation

enum HTTPRequestParser {
    static let maxHeaderBytes = 16 * 1_024
    static let maxBodyBytes = 64 * 1_024

    enum Result: Equatable {
        case incomplete
        case complete(HTTPRequest)
        case invalid(status: Int, reason: String)
    }

    private static let singleHeaders: Set<String> = [
        "host", "authorization", "origin", "content-length", "mcp-session-id", "content-type",
        "mcp-protocol-version",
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
