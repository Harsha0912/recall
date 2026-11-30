import Foundation
import RecallKit
import RecallStorage

/// The REST API and MCP over HTTP on 127.0.0.1, put together: the request
/// checks, the routes and the listener.
///
///     let server = HTTPServer(queries: queries, dataDirectory: folder)
///     let port = try await server.start(port: 3939)
public final class HTTPServer: Sendable {
    private let queries: RecallQueries
    private let token: ServerToken
    private let allowedOrigins: [String]
    private let listener = LockedListener()
    private let tickets = SearchPageTickets()
    /// The port the listener got. 0 until `start` returns.
    private let boundPort = PortBox()

    public init(queries: RecallQueries, dataDirectory: URL, allowedOrigins: [String] = []) {
        self.queries = queries
        self.token = ServerToken(dataDirectory: dataDirectory)
        self.allowedOrigins = allowedOrigins
    }

    /// Makes the token if there is none yet, then listens. Returns the port,
    /// which is the one asked for, or a free one when `port` is 0.
    public func start(port: UInt16) async throws -> UInt16 {
        _ = try token.loadOrCreate()
        // The Host check needs the port, but with port 0 the real port is
        // known only after the listener starts, so the check reads it later.
        let boundPort = boundPort
        let readToken: @Sendable () -> String? = { [token] in try? token.read() }
        let router = Router(
            queries: queries,
            mcp: MCPServer(queries: queries),
            requestGuard: RequestGuard(
                port: { boundPort.value },
                allowedOrigins: allowedOrigins,
                token: readToken
            ),
            searchPage: SearchPageRoutes(tickets: tickets, token: readToken)
        )
        let http = HTTPListener { request in await router.respond(to: request) }
        let actual = try await http.start(port: port)
        boundPort.value = actual
        listener.set(http)
        return actual
    }

    public func stop() {
        listener.set(nil)
        boundPort.value = 0
    }

    /// The address that opens the search page in a browser, with a one-time
    /// ticket in place of the token. Nil while the server is not running.
    public func searchPageURL() throws -> URL? {
        let port = boundPort.value
        guard port != 0 else { return nil }
        let ticket = try tickets.issue()
        return URL(string: "http://\(RecallServer.bindAddress):\(port)/ui/#ticket=\(ticket)")
    }
}

/// Holds the running listener so `stop()` can reach it from any thread.
private final class LockedListener: @unchecked Sendable {
    private var listener: HTTPListener?
    private let lock = NSLock()

    func set(_ new: HTTPListener?) {
        lock.lock()
        let old = listener
        listener = new
        lock.unlock()
        old?.stop()
    }
}

/// The port the listener got, written once after it starts.
private final class PortBox: @unchecked Sendable {
    private var stored: UInt16 = 0
    private let lock = NSLock()

    var value: UInt16 {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
