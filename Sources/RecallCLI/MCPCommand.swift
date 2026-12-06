import ArgumentParser
import Foundation
import RecallServer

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
            FileHandle.standardError.write(Data("recall mcp: \(error)\n".utf8))
            throw ExitCode.failure
        }
        FileHandle.standardError.write(Data("recall mcp: ready, \(data.directory.path)\n".utf8))
        await MCPStdio.run(MCPServer(queries: queries))
    }
}
