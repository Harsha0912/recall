import Foundation

/// Sends each request to the right endpoint, after `RequestGuard` checks it.
///
///     GET  /v1/health       no token, only {"status": "ok"}
///     GET  /v1/search       q, mode, kind, app, speaker, since, until, limit
///     GET  /v1/timeline     since, until, limit
///     GET  /v1/transcript   since, until, speaker, limit
///     GET  /v1/digest       date
///     GET  /v1/apps         limit; apps with screen text, newest first
///     GET  /v1/speakers     limit; speaker labels, newest first
///     GET  /v1/search/modes the search modes that work now
///     GET  /v1/frames       since, until, display, limit; frame times and ids
///     GET  /v1/frame        at or id, display; one frame as a JPEG
///     GET  /v1/context      at, span; the screen text and speech around a time
///     POST /v1/control      {"paused": true, "callMode": false}
///     POST /mcp             MCP over Streamable HTTP (JSON responses)
///
/// `SearchPageRoutes` adds the search page under `/ui/` and its ticket trade.
struct Router: Sendable {
    let queries: RecallQueries
    let mcp: MCPServer
    let requestGuard: RequestGuard
    let searchPage: SearchPageRoutes
    /// The clock for relative times. Tests pass a fixed one.
    var now: @Sendable () -> Date = { Date() }

    func respond(to request: HTTPRequest) async -> HTTPResponse {
        var response = await route(request)
        response.headers.merge(requestGuard.corsHeaders(for: request)) { _, cors in cors }
        return response
    }

    private func route(_ request: HTTPRequest) async -> HTTPResponse {
        let isPublic = request.path == "/v1/health" || SearchPageRoutes.isPublic(request)
        if let rejection = requestGuard.rejection(
            for: request,
            needsToken: !isPublic && request.method != "OPTIONS"
        ) {
            return .error(rejection)
        }
        // A browser asks first with OPTIONS. Only allowed origins get here.
        if request.method == "OPTIONS" {
            return HTTPResponse(status: 204)
        }
        let parameters = QueryParameters(request.query, now: now())
        do {
            if let page = try searchPage.respond(to: request) {
                return page
            }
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
            case ("POST", "/v1/control"):
                return .json(try queries.control(body: request.body))
            case ("POST", "/mcp"):
                return await mcpResponse(request.body)
            default:
                return .error(Self.noRoute(request))
            }
        } catch let error as APIError {
            return .error(error)
        } catch {
            return .error(APIError(status: 500, code: "internal", message: "\(error)"))
        }
    }

    /// A JSON-RPC message gets its answer as JSON. A notification has no
    /// answer, which Streamable HTTP says is 202 Accepted.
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
        "/v1/apps": "GET", "/v1/speakers": "GET", "/v1/search/modes": "GET",
        "/v1/frames": "GET", "/v1/frame": "GET", "/v1/context": "GET",
        "/v1/ui/ticket": "POST", "/v1/ui/session": "POST",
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
