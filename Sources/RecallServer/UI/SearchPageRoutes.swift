import Foundation

/// The routes of the search page: its static files, and the ticket trade
/// that gets a browser tab the token.
///
///     GET  /ui/                 the page (index.html), no token
///     GET  /ui/<file>           style.css, app.js and so on, no token
///     GET  /favicon.ico         204, no token; there is no icon
///     POST /v1/ui/ticket        token needed; a one-time ticket for the page
///     POST /v1/ui/session       {"ticket": "..."}, no token; answers the token
///
/// The files need no token because a browser cannot send one when it opens
/// a page, and they hold no captured data. Everything with data is behind
/// the token.
struct SearchPageRoutes: Sendable {
    let tickets: SearchPageTickets
    /// Reads the current token, like `RequestGuard` does.
    let token: @Sendable () -> String?

    /// Paths these routes answer without a token.
    static func isPublic(_ request: HTTPRequest) -> Bool {
        request.path == "/" || request.path == "/ui" || request.path.hasPrefix("/ui/")
            || request.path == "/favicon.ico"
            || (request.method == "POST" && request.path == "/v1/ui/session")
    }

    /// The response, or nil when the request is for another route.
    func respond(to request: HTTPRequest) throws -> HTTPResponse? {
        switch (request.method, request.path) {
        case ("GET", "/"), ("GET", "/ui"):
            return HTTPResponse(status: 308, headers: ["Location": "/ui/"])
        case ("GET", "/favicon.ico"):
            // Browsers ask for an icon on their own. There is none; say so
            // without an error in the browser's console.
            return HTTPResponse(status: 204)
        case ("GET", let path) where path.hasPrefix("/ui/"):
            return try staticFile(String(path.dropFirst("/ui/".count)))
        case ("POST", "/v1/ui/ticket"):
            let ticket = try tickets.issue()
            return .json(TicketResponse(ticket: ticket, path: "/ui/#ticket=\(ticket)"))
        case ("POST", "/v1/ui/session"):
            return .json(try session(body: request.body))
        default:
            return nil
        }
    }

    private func staticFile(_ name: String) throws -> HTTPResponse {
        guard SearchPageFiles.folder != nil else {
            throw APIError(
                status: 503,
                code: "page_missing",
                message: "The search page files are missing. Rebuild with scripts/build-app.sh."
            )
        }
        guard let (data, type) = SearchPageFiles.file(named: name.isEmpty ? "index.html" : name)
        else {
            throw APIError.notFound("The search page has no file \(name).")
        }
        return HTTPResponse(status: 200, headers: ["Content-Type": type], body: data)
    }

    private func session(body: Data) throws -> SessionResponse {
        let ticket = try? JSONDecoder().decode(SessionRequest.self, from: body).ticket
        guard let ticket, tickets.redeem(ticket), let token = token() else {
            throw APIError(
                status: 403,
                code: "bad_ticket",
                message: "This link was already used or is more than two minutes old. "
                    + "Run `recall ui` again."
            )
        }
        return SessionResponse(token: token)
    }

    private struct TicketResponse: Encodable {
        var ticket: String
        /// Add this to `http://127.0.0.1:<port>` to open the page.
        var path: String
    }

    private struct SessionRequest: Decodable {
        var ticket: String
    }

    private struct SessionResponse: Encodable {
        var token: String
    }
}
