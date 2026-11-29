/// Milestone 2 fills this module with a small web server so other tools can
/// search your history: a REST API and an MCP server for AI assistants.
///
/// The one rule decided now is that it only listens on this Mac. Nothing on
/// the network can reach your history.
public enum RecallServer {
    /// The loopback address. Binding here keeps the server off the network.
    public static let bindAddress = "127.0.0.1"
}
