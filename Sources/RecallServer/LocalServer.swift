import Foundation
import RecallCore
import RecallKit
import RecallStorage

/// The REST and MCP server on 127.0.0.1, started and stopped with the app.
///
/// It runs only when `config.json` has `"server": {"enabled": true}`. Off
/// is the default, because while it runs any program on this Mac that can
/// read the token file can read your history.
public actor LocalServer: CaptureSource {
    public nonisolated let name = "Local server"

    private let settings: ServerSettings
    private let server: HTTPServer
    private var status = "off. Turn it on with \"server\": {\"enabled\": true} in config.json"

    /// Searches with `searcher`. Without one it runs `SearchService` with no
    /// meaning model, so hybrid searches run as keyword.
    public init(
        context: CaptureContext,
        control: RecordingControl,
        searcher: (any SearchProviding)? = nil
    ) {
        settings = context.config.server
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

    /// Does nothing when the server is off. A busy port throws, and the app
    /// shows the message as this source's status line.
    public func start() async throws {
        guard settings.isEnabled else { return }
        let port = try await server.start(port: UInt16(settings.resolvedPort))
        status = "listening on \(RecallServer.bindAddress):\(port)"
    }

    public func stop() async {
        server.stop()
        if settings.isEnabled {
            status = "stopped"
        }
    }

    /// The server keeps answering while recording is paused, so it ignores
    /// the switches.
    public func apply(_ state: RecordingState) async {}

    public func statusLine() async -> String {
        status
    }

    /// The address that opens the search page with a one-time ticket, for
    /// a menu item to pass to `NSWorkspace.shared.open`. Nil while the
    /// server is off.
    public func searchPageURL() throws -> URL? {
        try server.searchPageURL()
    }
}
