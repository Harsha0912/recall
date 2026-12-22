import Foundation

struct Router: Sendable {
    let queries: RecallQueries
    let claude: RecallQueries
    let mcp: MCPServer
    let requestGuard: RequestGuard
    let searchPage: SearchPageRoutes
    var now: @Sendable () -> Date = { Date() }

    func respond(to request: HTTPRequest) async -> HTTPResponse {
        withCORSHeaders(await route(request), for: request)
    }

    func refusal(of request: HTTPRequest) -> HTTPResponse? {
        do {
            _ = try authorize(request)
            return nil
        } catch {
            return withCORSHeaders(Self.failure(error), for: request)
        }
    }

    private func withCORSHeaders(
        _ response: HTTPResponse,
        for request: HTTPRequest
    ) -> HTTPResponse {
        var response = response
        response.headers.merge(requestGuard.corsHeaders(for: request)) { _, cors in cors }
        return response
    }

    private func authorize(_ request: HTTPRequest) throws -> String? {
        let isPublic = request.path == "/v1/health" || SearchPageRoutes.isPublic(request)
        return try requestGuard.authorize(
            request,
            needsToken: !isPublic && request.method != "OPTIONS"
        )
    }

    private static func failure(_ error: any Error) -> HTTPResponse {
        .error(
            error as? APIError
                ?? APIError(status: 500, code: "internal", message: "\(error)")
        )
    }

    private func route(_ request: HTTPRequest) async -> HTTPResponse {
        do {
            let authorized = try authorize(request)
            if request.method == "OPTIONS" {
                return HTTPResponse(status: 204)
            }
            let parameters = QueryParameters(request.query, now: now())
            if let page = try searchPage.respond(to: request, authorizedToken: authorized) {
                return page
            }
            switch (request.method, request.path) {
            case ("POST", "/mcp"):
                return await mcpResponse(request.body)
            case ("GET", "/v1/recording"):
                try parameters.requireOnly([])
                return .json(queries.recordingControl.currentOrPaused())
            case ("POST", "/v1/control"):
                return .json(try queries.control(body: request.body))
            default:
                break
            }
            let queries = try authorized == nil ? self.queries : claude.refreshingClaudeFilter()
            switch (request.method, request.path) {
            case ("GET", "/v1/health"):
                return .json(["status": "ok"])
            case ("GET", "/v1/search"):
                return .json(try await queries.search(parameters))
            case ("GET", "/v1/timeline"):
                return .json(try queries.timeline(parameters))
            case ("GET", "/v1/transcript"):
                return .json(try queries.transcript(parameters))
            case ("GET", "/v1/digest"):
                return .json(try queries.digest(parameters))
            case ("GET", "/v1/apps"):
                return .json(try queries.apps(parameters))
            case ("GET", "/v1/activity"):
                return .json(try queries.recentActivity(parameters))
            case ("GET", "/v1/searches"):
                return .json(try queries.webSearches(parameters))
            case ("GET", "/v1/speakers"):
                return .json(try queries.speakers(parameters))
            case ("GET", "/v1/search/modes"):
                return .json(try queries.searchModes(parameters))
            case ("GET", "/v1/frames"):
                return .json(try queries.frames(parameters))
            case ("GET", "/v1/frame"):
                return try await queries.frameImage(parameters).response
            case ("GET", "/v1/context"):
                return .json(try queries.context(parameters))
            default:
                return .error(Self.noRoute(request))
            }
        } catch {
            return Self.failure(error)
        }
    }

    private func mcpResponse(_ body: Data) async -> HTTPResponse {
        guard let reply = await mcp.handle(body) else {
            return HTTPResponse(status: 202)
        }
        return HTTPResponse(
            status: 200,
            headers: ["Content-Type": "application/json"],
            body: reply
        )
    }

    private static let routes: [String: String] = [
        "/v1/health": "GET", "/v1/search": "GET", "/v1/timeline": "GET",
        "/v1/transcript": "GET", "/v1/digest": "GET", "/v1/control": "POST", "/mcp": "POST",
        "/v1/apps": "GET", "/v1/speakers": "GET", "/v1/search/modes": "GET", "/v1/searches": "GET",
        "/v1/activity": "GET", "/v1/frames": "GET", "/v1/frame": "GET", "/v1/context": "GET",
        "/v1/ui/ticket": "POST", "/v1/ui/session": "POST", "/v1/recording": "GET",
    ]

    private static func noRoute(_ request: HTTPRequest) -> APIError {
        if let method = routes[request.path] {
            return APIError(
                status: 405,
                code: "method_not_allowed",
                message: "\(request.path) takes \(method) only."
            )
        }
        return .notFound("No endpoint at \(request.path). Try GET /v1/health.")
    }
}
