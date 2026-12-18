import Foundation
import RecallCore
import RecallKit
import RecallStorage

public actor LocalServer: CaptureSource {
    public nonisolated let name = "Local server"
    public private(set) var isEnabled: Bool

    public static let firstRetry: TimeInterval = 2
    public static let longestRetry: TimeInterval = 60

    private let settings: ServerSettings
    private let server: HTTPServer
    private let retryWait: @Sendable (TimeInterval) async throws -> Void
    private let beforeListening: @Sendable () async -> Void
    private static let offStatus =
        "off. In the Recall menu, choose Settings… > Advanced > Local Server, or run `recall server on`"
    private var status = LocalServer.offStatus
    private var wanted = false
    private var failures = 0
    private var retryTask: Task<Void, Never>?
    private var pendingListen: Task<UInt16, any Error>?
    private let attempts = AttemptCounter()

    public init(
        context: CaptureContext,
        control: RecordingControl,
        searcher: (any SearchProviding)? = nil,
        retryWait: @escaping @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0))
        },
        beforeListening: @escaping @Sendable () async -> Void = {}
    ) {
        settings = context.config.server
        isEnabled = settings.isEnabled
        self.retryWait = retryWait
        self.beforeListening = beforeListening
        let queries = RecallQueries(
            database: context.database,
            searcher: searcher ?? ServiceSearch(database: context.database, engine: nil),
            control: control,
            dataDirectory: context.dataDirectory,
            mediaFiles: context.mediaFiles
        )
        server = HTTPServer(
            queries: queries,
            dataDirectory: context.dataDirectory,
            allowedOrigins: settings.allowedOrigins ?? [],
            claudeHidden: context.config.claudeHidden
        )
    }

    public func start() async throws {
        guard isEnabled else { return }
        begin()
        await listen()
    }

    public func stop() async {
        wanted = false
        attempts.advance()
        retryTask?.cancel()
        retryTask = nil
        server.stop()
        await server.clearFrameCache()
        if isEnabled {
            status = "stopped"
        }
    }

    public func setEnabled(_ enabled: Bool) async throws {
        guard enabled != isEnabled else { return }
        if enabled {
            isEnabled = true
            begin()
            do {
                if let port = try await open() {
                    status = "listening on \(RecallServer.bindAddress):\(port)"
                }
            } catch {
                wanted = false
                status = "could not start: \(error)"
                throw error
            }
        } else {
            await stop()
            isEnabled = false
            status = Self.offStatus
        }
    }

    public func clearFrameCache() async {
        await server.clearFrameCache()
    }

    public func discardBuffered() async {
        await clearFrameCache()
    }

    public func apply(_ state: RecordingState) async {}

    nonisolated package var hasActiveRequests: Bool {
        server.hasActiveRequests
    }

    public func statusLine() async -> String {
        status
    }

    public func searchPageURL() throws -> URL? {
        try server.searchPageURL()
    }

    public static func retryDelay(afterFailures failures: Int) -> TimeInterval {
        let doublings = Double(max(0, min(failures - 1, 10)))
        return min(longestRetry, firstRetry * pow(2, doublings))
    }

    private func begin() {
        wanted = true
        attempts.advance()
        failures = 0
        retryTask?.cancel()
        retryTask = nil
    }

    private func open() async throws -> UInt16? {
        guard wanted else { return nil }
        let attempt = attempts.current
        if let pendingListen {
            _ = try? await pendingListen.value
        }
        guard wanted, attempt == attempts.current else { return nil }
        let opening = Task { [server, attempts, beforeListening, port = settings.resolvedPort] in
            await beforeListening()
            let bound = try await server.start(port: UInt16(port))
            guard attempts.current == attempt else {
                server.stop()
                throw CancellationError()
            }
            return bound
        }
        pendingListen = opening
        do {
            return try await opening.value
        } catch is CancellationError {
            return nil
        }
    }

    private func listen() async {
        let attempt = attempts.current
        do {
            guard let port = try await open() else { return }
            failures = 0
            status = "listening on \(RecallServer.bindAddress):\(port)"
        } catch {
            guard wanted, attempt == attempts.current else { return }
            failures += 1
            let delay = Self.retryDelay(afterFailures: failures)
            status =
                "could not listen on port \(settings.resolvedPort) (\(error)), "
                + "trying again in \(Int(delay.rounded(.up))) s"
            let wait = retryWait
            retryTask?.cancel()
            retryTask = Task { [weak self] in
                try? await wait(delay)
                guard !Task.isCancelled else { return }
                await self?.listen()
            }
        }
    }
}

private final class AttemptCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var current: Int { lock.withLock { value } }

    func advance() {
        lock.withLock { value += 1 }
    }
}
