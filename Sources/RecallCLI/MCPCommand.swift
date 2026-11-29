import ArgumentParser
import Foundation
import RecallServer

/// `recall mcp` is the MCP server that Claude Code and Claude Desktop start
/// themselves. They talk to it over standard input and output.
///
/// It reads the database directly with the key from the Keychain, so it
/// must be the `recall` inside Recall.app, signed like the app. Any other
/// copy makes macOS ask for your Keychain password. README.md shows the
/// client settings.
struct MCPCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Run the MCP server over standard input and output, for AI assistants."
    )

    @OptionGroup var data: DataOptions

    func run() async throws {
        let queries: RecallQueries
        do {
            queries = try ServerSetup.queries(dataDirectory: data.directory)
        } catch {
            // Standard output belongs to the MCP client, so errors go to
            // standard error, which clients show in their logs.
            FileHandle.standardError.write(Data("recall mcp: \(error)\n".utf8))
            throw ExitCode.failure
        }
        FileHandle.standardError.write(Data("recall mcp: ready, \(data.directory.path)\n".utf8))
        await MCPStdio.run(MCPServer(queries: queries))
    }
}
