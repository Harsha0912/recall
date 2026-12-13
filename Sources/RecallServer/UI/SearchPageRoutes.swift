import Foundation

struct SearchPageRoutes: Sendable {
    private let tickets = SearchPageTickets()
    let readToken: @Sendable () -> String?
    let pageToken: @Sendable (String) -> String

    init(
        readToken: @escaping @Sendable () -> String?,
        pageToken: @escaping @Sendable (String) -> String
    ) {
        self.readToken = readToken
        self.pageToken = pageToken
    }

    func issueTicket() throws -> String {
        guard let current = readToken() else { throw APIError.unauthorized }
        return try tickets.issue(for: pageToken(current))
    }

    static func isPublic(_ request: HTTPRequest) -> Bool {
        request.path == "/" || request.path == "/ui" || request.path.hasPrefix("/ui/")
            || request.path == "/favicon.ico"
            || (request.method == "POST" && request.path == "/v1/ui/session")
    }

    func respond(to request: HTTPRequest, authorizedToken: String?) throws -> HTTPResponse? {
        switch (request.method, request.path) {
        case ("GET", "/"), ("GET", "/ui"):
            return HTTPResponse(status: 308, headers: ["Location": "/ui/"])
        case ("GET", "/favicon.ico"):
            return HTTPResponse(status: 204)
        case ("GET", let path) where path.hasPrefix("/ui/"):
            return try staticFile(String(path.dropFirst("/ui/".count)))
        case ("POST", "/v1/ui/ticket"):
            guard let authorizedToken else { throw APIError.unauthorized }
            let ticket = try tickets.issue(for: pageToken(authorizedToken))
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
        guard let ticket, let token = readToken().map(pageToken),
            tickets.redeem(ticket, for: token)
        else {
            throw APIError(
                status: 403,
                code: "bad_ticket",
                message: "This link is no longer valid. "
                    + "Run `recall ui` in Terminal to open a new link."
            )
        }
        return SessionResponse(token: token)
    }

    private struct TicketResponse: Encodable {
        var ticket: String
        var path: String
    }

    private struct SessionRequest: Decodable {
        var ticket: String
    }

    private struct SessionResponse: Encodable {
        var token: String
    }
}
