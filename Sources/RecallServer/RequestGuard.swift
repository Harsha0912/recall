import Foundation

/// The checks every request passes before it reaches an endpoint.
///
/// - Host must be `127.0.0.1:<port>` or `localhost:<port>`. A web page can
///   point its own domain name at 127.0.0.1 (DNS rebinding); the browser
///   then sends that domain as Host, and this check turns it away.
/// - A request with an Origin header comes from a web page. It is refused
///   unless `allowedOrigins` lists that page, so a site you visit cannot
///   reach the server from your browser. The one page always allowed is
///   the server's own search page: an Origin of `http://` plus the Host
///   that already passed the check above.
/// - Every endpoint except health needs `Authorization: Bearer <token>`.
struct RequestGuard: Sendable {
    /// The port the server listens on, read when a request arrives.
    var port: @Sendable () -> UInt16
    var allowedOrigins: [String]
    /// Reads the current token. Reading on every request means
    /// `recall server rotate-token` takes effect at once.
    var token: @Sendable () -> String?

    /// The error to answer with, or nil when the request may go on.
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
        if needsToken && !hasValidToken(request) {
            return .unauthorized
        }
        return nil
    }

    private func hasValidToken(_ request: HTTPRequest) -> Bool {
        guard let expected = token(), let header = request.headers["authorization"] else {
            return false
        }
        let prefix = "Bearer "
        guard header.hasPrefix(prefix) else { return false }
        return Self.constantTimeEqual(String(header.dropFirst(prefix.count)), expected)
    }

    /// Compares every byte, even after the first difference, so the time a
    /// check takes does not reveal how much of a guessed token was right.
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

    /// The CORS headers for a request from an allowed web page. Empty for
    /// everyone else, which is the default since `allowedOrigins` starts empty.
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
