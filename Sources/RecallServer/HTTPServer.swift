import Foundation
import RecallKit
import RecallStorage

public final class HTTPServer: Sendable {
    private let queries: RecallQueries
    private let token: ServerToken
    private let allowedOrigins: [String]
    private let listener = LockedListener()
    private let tickets = SearchPageTickets()
    private let boundPort = PortBox()

    public init(queries: RecallQueries, dataDirectory: URL, allowedOrigins: [String] = []) {
        self.queries = queries
        self.token = ServerToken(dataDirectory: dataDirectory)
        self.allowedOrigins = allowedOrigins
    }

    public func start(port: UInt16) async throws -> UInt16 {
        _ = try token.loadOrCreate()
        let readOnlyToken = try ServerToken.randomToken()
        let boundPort = boundPort
        let readToken: @Sendable () -> String? = { [token] in try? token.read() }
        let router = Router(
            queries: queries,
            mcp: MCPServer(queries: queries),
            requestGuard: RequestGuard(
                port: { boundPort.value },
                allowedOrigins: allowedOrigins,
                token: readToken,
                readOnlyToken: readOnlyToken
            ),
            searchPage: SearchPageRoutes(tickets: tickets, readOnlyToken: readOnlyToken)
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
        let frameCache = queries.frameCache
        Task { await frameCache.clear() }
    }

    public func clearFrameCache() async {
        await queries.frameCache.clear()
    }

    public func deleteDecryptedFrames() async {
        await queries.frameCache.deleteAll()
    }

    public func searchPageURL() throws -> URL? {
        let port = boundPort.value
        guard port != 0 else { return nil }
        let ticket = try tickets.issue()
        return URL(string: "http://\(RecallServer.bindAddress):\(port)/ui/#ticket=\(ticket)")
    }
}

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

private final class PortBox: @unchecked Sendable {
    private var stored: UInt16 = 0
    private let lock = NSLock()

    var value: UInt16 {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
