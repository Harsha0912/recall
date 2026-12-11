import Foundation
import RecallCore
import RecallKit
import RecallStorage

public actor LocalServer: CaptureSource {
    public nonisolated let name = "Local server"
    public nonisolated let isEnabled: Bool

    private let settings: ServerSettings
    private let server: HTTPServer
    private var status = "off. Turn it on with \"server\": {\"enabled\": true} in config.json"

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
