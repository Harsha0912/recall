import Foundation

/// Sends each request to the right endpoint, after `RequestGuard` checks it.
///
///     GET  /v1/health       no token, only {"status": "ok"}
///     GET  /v1/search       q, mode, kind, app, speaker, since, until, limit
///     GET  /v1/timeline     since, until, limit
///     GET  /v1/transcript   since, until, speaker, limit
///     GET  /v1/digest       date
///     POST /v1/control      {"paused": true, "callMode": false}
///     POST /mcp             MCP over Streamable HTTP (JSON responses)
struct Router: Sendable {
    let queries: RecallQueries
    let mcp: MCPServer
    let requestGuard: RequestGuard
    /// The clock for relative times. Tests pass a fixed one.
    var now: @Sendable () -> Date = { Date() }

    func respond(to request: HTTPRequest) async -> HTTPResponse {
        var response = await route(request)
        response.headers.merge(requestGuard.corsHeaders(for: request)) { _, cors in cors }
        return response
    }

    private func route(_ request: HTTPRequest) async -> HTTPResponse {
        let isHealth = request.path == "/v1/health"
        if let rejection = requestGuard.rejection(
            for: request,
            needsToken: !isHealth && request.method != "OPTIONS"
        ) {
            return .error(rejection)
        }
        // A browser asks first with OPTIONS. Only allowed origins get here.
        if request.method == "OPTIONS" {
            return HTTPResponse(status: 204)
        }
        let parameters = QueryParameters(request.query, now: now())
        do {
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
