import Foundation

/// Answers MCP messages: JSON-RPC 2.0 requests from an AI assistant such as
/// Claude Code or Claude Desktop.
///
/// It only does the parts of MCP that Recall needs: `initialize`, `ping`,
/// `tools/list` and `tools/call`. The transport (stdio or HTTP) hands each
/// message in as bytes and sends back what `handle` returns.
public struct MCPServer: Sendable {
    /// Protocol versions we can speak, newest first. The client asks for one
    /// in `initialize`; we agree to it when we know it, else offer the newest.
    static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    let tools: MCPTools

    public init(queries: RecallQueries) {
        tools = MCPTools(queries: queries)
    }

    /// Answers one message. Returns nil for a notification, which gets no reply.
    public func handle(_ message: Data) async -> Data? {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: message) else {
            return encode(.failure(id: .null, code: -32_700, message: "Not valid JSON."))
        }
        guard let fields = value.objectValue, let method = fields["method"]?.stringValue else {
            let id = value.objectValue?["id"] ?? .null
            return encode(.failure(id: id, code: -32_600, message: "Not a JSON-RPC request."))
        }
        guard let id = fields["id"] else {
            return nil
        }
        let params = fields["params"]?.objectValue ?? [:]
        return encode(await reply(to: method, id: id, params: params))
    }

    private func reply(to method: String, id: JSONValue, params: [String: JSONValue]) async
        -> JSONRPCReply
    {
        switch method {
        case "initialize":
            return .success(id: id, result: initializeResult(params))
        case "ping":
            return .success(id: id, result: .object([:]))
        case "tools/list":
            return .success(id: id, result: .object(["tools": .array(MCPTools.definitions)]))
        case "tools/call":
            return await callTool(id: id, params: params)
        default:
            return .failure(id: id, code: -32_601, message: "Unknown method \(method).")
        }
    }

    private func initializeResult(_ params: [String: JSONValue]) -> JSONValue {
        let asked = params["protocolVersion"]?.stringValue ?? ""
        let version = Self.protocolVersions.contains(asked) ? asked : Self.protocolVersions[0]
        return .object([
            "protocolVersion": .string(version),
            "capabilities": .object(["tools": .object([:])]),
            "serverInfo": .object(["name": .string("recall"), "version": .string(serverVersion)]),
            "instructions": .string(
                "Search and read what the user saw on screen and heard on this Mac. "
                    + "Times are ISO 8601. Snippets mark matching words with **."
            ),
        ])
    }

    private func callTool(id: JSONValue, params: [String: JSONValue]) async -> JSONRPCReply {
        guard let name = params["name"]?.stringValue, MCPTools.names.contains(name) else {
            return .failure(id: id, code: -32_602, message: "Unknown tool.")
        }
        let arguments = params["arguments"]?.objectValue ?? [:]
        return .success(id: id, result: await tools.call(name, arguments: arguments))
    }

    private var serverVersion: String { RecallServer.version }

    private func encode(_ reply: JSONRPCReply) -> Data? {
        try? ServerJSON.encoder.encode(reply.json)
    }
}

/// The two shapes of a JSON-RPC answer.
enum JSONRPCReply {
    case success(id: JSONValue, result: JSONValue)
    case failure(id: JSONValue, code: Int, message: String)

    var json: JSONValue {
        switch self {
        case .success(let id, let result):
            return .object(["jsonrpc": .string("2.0"), "id": id, "result": result])
        case .failure(let id, let code, let message):
            let error = JSONValue.object(["code": .integer(code), "message": .string(message)])
            return .object(["jsonrpc": .string("2.0"), "id": id, "error": error])
        }
    }
}
