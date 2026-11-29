import Foundation

/// Runs an `MCPServer` over standard input and output, which is how Claude
/// Code and Claude Desktop talk to a server they start themselves.
///
/// Each message is one line of JSON. Replies go to standard output, one per
/// line. Nothing else may be printed there, so logs go to standard error.
public enum MCPStdio {
    /// Reads messages until the client closes standard input.
    public static func run(
        _ server: MCPServer,
        readLine: () -> String? = { Swift.readLine(strippingNewline: true) },
        write: (Data) -> Void = { FileHandle.standardOutput.write($0) }
    ) async {
        while let line = readLine() {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            if let reply = await server.handle(Data(line.utf8)) {
                write(reply + Data("\n".utf8))
            }
        }
    }
}
