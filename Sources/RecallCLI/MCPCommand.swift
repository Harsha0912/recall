import ArgumentParser
import Foundation
import RecallServer

struct MCPCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Run the MCP server over standard input and output, for AI assistants."
    )

    @OptionGroup var data: DataOptions

    @Option(help: .hidden) var registration: String?

    func run() async throws {
        let queries: RecallQueries?
        do {
            queries = try ServerSetup.recordedQueries(dataDirectory: data.directory)
        } catch {
            FileHandle.standardError.write(Data("recall mcp: \(error)\n".utf8))
            throw ExitCode.failure
        }
        let state = queries == nil ? "no recordings yet" : "ready"
        FileHandle.standardError.write(Data("recall mcp: \(state), \(data.directory.path)\n".utf8))
        let activity = MCPActivity(
            dataDirectory: data.directory,
            registration: registration.flatMap(UUID.init(uuidString:))
        )
        guard let queries else {
            await MCPStdio.run(MCPServer(nothingRecordedIn: data.directory, activity: activity))
            return
        }
        await MCPStdio.run(MCPServer(queries: queries, activity: activity))
    }
}
