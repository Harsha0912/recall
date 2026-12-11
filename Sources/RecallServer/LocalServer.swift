import Foundation
import RecallCore
import RecallKit
import RecallStorage

public actor LocalServer: CaptureSource {
    public nonisolated let name = "Local server"
    public private(set) var isEnabled: Bool

    private let settings: ServerSettings
    private let server: HTTPServer
    private static let offStatus = "off. Turn it on in the Recall menu"
    private var status = LocalServer.offStatus

    public init(
        context: CaptureContext,
        control: RecordingControl,
        searcher: (any SearchProviding)? = nil
    ) {
        settings = context.config.server
        isEnabled = settings.isEnabled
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
        guard isEnabled else { return }
        let port = try await server.start(port: UInt16(settings.resolvedPort))
        status = "listening on \(RecallServer.bindAddress):\(port)"
    }

    public func stop() async {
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
            do {
                try await start()
            } catch {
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

    public func apply(_ state: RecordingState) async {}

    public func statusLine() async -> String {
        status
    }

    public func searchPageURL() throws -> URL? {
        try server.searchPageURL()
    }
}
