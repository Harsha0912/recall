import Foundation

struct RequestGuard: Sendable {
    var port: @Sendable () -> UInt16
    var allowedOrigins: [String]
    var token: @Sendable () -> String?
    var readOnlyToken: @Sendable () -> String?

    func rejection(for request: HTTPRequest, needsToken: Bool) -> APIError? {
        let port = port()
        let allowedHosts = ["127.0.0.1:\(port)", "localhost:\(port)"]
        guard let host = request.headers["host"]?.lowercased(), allowedHosts.contains(host) else {
            return APIError(
                status: 403,
                code: "bad_host",
                message: "The Host header must be 127.0.0.1:\(port) or localhost:\(port)."
            )
        }
        if let origin = request.headers["origin"], origin != "http://\(host)",
            !allowedOrigins.contains(origin)
        {
            return APIError(
                status: 403,
                code: "origin_not_allowed",
                message: "Requests from web pages are refused. To allow \(origin), add it to "
                    + "\"server\": {\"allowedOrigins\": [...]} in config.json."
            )
        }
        guard needsToken, !sends(token(), in: request) else {
            return nil
        }
        guard sends(readOnlyToken(), in: request) else {
            return .unauthorized
        }
        return request.method == "GET" ? nil : .readOnlyToken
    }

    private func sends(_ expected: String?, in request: HTTPRequest) -> Bool {
        guard let expected, let header = request.headers["authorization"] else {
            return false
        }
        let prefix = "Bearer "
        guard header.hasPrefix(prefix) else { return false }
        return Self.constantTimeEqual(String(header.dropFirst(prefix.count)), expected)
    }

    static func constantTimeEqual(_ left: String, _ right: String) -> Bool {
        let leftBytes = Array(left.utf8)
        let rightBytes = Array(right.utf8)
        guard leftBytes.count == rightBytes.count else { return false }
        var difference: UInt8 = 0
        for index in leftBytes.indices {
            difference |= leftBytes[index] ^ rightBytes[index]
        }
        return difference == 0
    }

    func corsHeaders(for request: HTTPRequest) -> [String: String] {
        guard let origin = request.headers["origin"], allowedOrigins.contains(origin) else {
            return [:]
        }
        return [
            "Access-Control-Allow-Origin": origin,
            "Access-Control-Allow-Headers": "Authorization, Content-Type",
            "Access-Control-Allow-Methods": "GET, POST",
            "Vary": "Origin",
        ]
    }
}
