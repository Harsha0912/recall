import Foundation
import RecallCore
import RecallKit
import RecallStorage

public actor LocalServer: CaptureSource {
    public nonisolated let name = "Local server"

    public static let firstRetry: TimeInterval = 2
    public static let longestRetry: TimeInterval = 60

    private let settings: ServerSettings
    private let server: HTTPServer
    private let retryWait: @Sendable (TimeInterval) async throws -> Void
    private var status = "off. Turn it on with \"server\": {\"enabled\": true} in config.json"
    private var wanted = false
    private var failures = 0
    private var retryTask: Task<Void, Never>?

    public init(
        context: CaptureContext,
        control: RecordingControl,
        searcher: (any SearchProviding)? = nil,
        retryWait: @escaping @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0))
        }
    ) {
        settings = context.config.server
        self.retryWait = retryWait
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
            allowedOrigins: settings.allowedOrigins ?? []
        )
    }

    public func start() async throws {
        guard settings.isEnabled else { return }
        wanted = true
        failures = 0
        retryTask?.cancel()
        retryTask = nil
        await listen()
    }

    public func stop() async {
        wanted = false
        retryTask?.cancel()
        retryTask = nil
        server.stop()
        if settings.isEnabled {
            status = "stopped"
        }
    }

    public func apply(_ state: RecordingState) async {}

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

    private func listen() async {
        guard wanted else { return }
        do {
            let port = try await server.start(port: UInt16(settings.resolvedPort))
            failures = 0
            status = "listening on \(RecallServer.bindAddress):\(port)"
        } catch {
            failures += 1
            let delay = Self.retryDelay(afterFailures: failures)
            status =
                "could not listen on port \(settings.resolvedPort) (\(error)), "
                + "trying again in \(Int(delay.rounded(.up))) s"
            let wait = retryWait
            retryTask = Task { [weak self] in
                try? await wait(delay)
                guard !Task.isCancelled else { return }
                await self?.listen()
            }
        }
    }
}
