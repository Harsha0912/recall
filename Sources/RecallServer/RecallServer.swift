import RecallCore

/// A small web server so other tools can search your history: a REST API
/// and an MCP server for AI assistants. `LocalServer` runs it inside the
/// app, and `recall server run` and `recall mcp` run it from a terminal.
///
/// The one rule decided first is that it only listens on this Mac. Nothing
/// on the network can reach your history.
public enum RecallServer {
    /// The loopback address. Binding here keeps the server off the network.
    public static let bindAddress = "127.0.0.1"

    /// The version the server reports to MCP clients.
    public static let version = RecallVersion.current
}
