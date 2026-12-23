import CryptoKit
import Foundation
import RecallCore
import RecallKit
import RecallStorage

public final class HTTPServer: Sendable {
    private let queries: RecallQueries
    private let claude: RecallQueries
    private let token: ServerToken
    private let allowedOrigins: [String]
    private let listener = LockedListener()
    private let activity = RequestActivity()
    private let lanes: RequestLanes

    public convenience init(
        queries: RecallQueries,
        dataDirectory: URL,
        allowedOrigins: [String] = [],
        claudeHidden: ShareFilter
    ) {
        self.init(
            queries: queries,
            dataDirectory: dataDirectory,
            allowedOrigins: allowedOrigins,
            claudeHidden: claudeHidden,
            lanes: .shared
        )
    }

    init(
        queries: RecallQueries,
        dataDirectory: URL,
        allowedOrigins: [String] = [],
        claudeHidden: ShareFilter,
        lanes: RequestLanes
    ) {
        self.queries = queries
        self.claude = queries.hiding(claudeHidden)
        self.token = ServerToken(dataDirectory: dataDirectory)
        self.allowedOrigins = allowedOrigins
        self.lanes = lanes
    }

    public func start(
        port: UInt16,
        onFailure: @escaping @Sendable (ServerStartError) -> Void = { _ in }
    ) async throws -> UInt16 {
        let attempt = listener.begin()
        guard queries.database.isInPlace else { throw HistoryMoved() }
        _ = try token.loadOrCreate()
        let secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let page = SearchPageRoutes(
            readToken: { [token] in try? token.read() },
            pageToken: { HTTPServer.pageToken(for: $0, secret: secret) }
        )
        let router = Router(
            queries: queries,
            claude: claude,
            mcp: MCPServer(queries: claude),
            requestGuard: RequestGuard(
                port: { [weak listener] in listener?.port(for: attempt) },
                allowedOrigins: allowedOrigins,
                token: page.readToken,
                readOnlyToken: page.pageToken
            ),
            searchPage: page
        )
        let http = HTTPListener(
            activity: activity,
            lanes: lanes,
            refusal: { router.refusal(of: $0) }
        ) { request in
            await router.respond(to: request)
        }
        let actual = try await http.start(port: port) { [weak listener] error in
            if listener?.lose(attempt, because: error) == true { onFailure(error) }
        }
        guard listener.install(http, port: actual, page: page, attempt: attempt) else {
            http.stop()
            throw listener.loss(of: attempt) ?? CancellationError()
        }
        return actual
    }

    var isListening: Bool { listener.current != nil }

    var lastLoss: ServerStartError? { listener.lastLoss }

    static func pageToken(for serverToken: String, secret: Data) -> String {
        let key = SymmetricKey(data: secret)
        let code = HMAC<SHA256>.authenticationCode(for: Data(serverToken.utf8), using: key)
        return code.map { String(format: "%02x", $0) }.joined()
    }

    package var hasActiveRequests: Bool { activity.isBusy }

    public func stop() {
        listener.stop()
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
        guard let active = listener.current else { return nil }
        let ticket = try active.page.issueTicket()
        guard listener.port(for: active.attempt) != nil else { return nil }
        return URL(string: "http://\(RecallServer.bindAddress):\(active.port)/ui/#ticket=\(ticket)")
    }
}

final class LockedListener: @unchecked Sendable {
    struct Active {
        let http: HTTPListener
        let port: UInt16
        let page: SearchPageRoutes
        let attempt: UUID
    }

    private let lock = NSLock()
    private var latest = UUID()
    private var active: Active?
    private var lost: (attempt: UUID, error: ServerStartError)?

    var current: Active? { lock.withLock { active } }

    func port(for attempt: UUID) -> UInt16? {
        lock.withLock { active?.attempt == attempt ? active?.port : nil }
    }

    func begin() -> UUID {
        lock.withLock {
            latest = UUID()
            lost = nil
            return latest
        }
    }

    func lose(_ attempt: UUID, because error: ServerStartError) -> Bool {
        lock.withLock {
            guard latest == attempt else { return false }
            lost = (attempt, error)
            let wasActive = active?.attempt == attempt
            if wasActive { active = nil }
            return wasActive
        }
    }

    var lastLoss: ServerStartError? { lock.withLock { lost?.error } }

    func loss(of attempt: UUID) -> ServerStartError? {
        lock.withLock { lost?.attempt == attempt ? lost?.error : nil }
    }

    func install(
        _ http: HTTPListener,
        port: UInt16,
        page: SearchPageRoutes,
        attempt: UUID
    ) -> Bool {
        lock.lock()
        guard latest == attempt, lost == nil else {
            lock.unlock()
            return false
        }
        let old = active
        active = Active(http: http, port: port, page: page, attempt: attempt)
        lock.unlock()
        old?.http.stop()
        return true
    }

    func stop() {
        let old = lock.withLock {
            latest = UUID()
            defer { active = nil }
            return active
        }
        old?.http.stop()
    }
}
