import ArgumentParser
import Foundation
import RecallKit
import RecallServer

struct MCPCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Run the MCP server over standard input and output, for AI assistants."
    )

    @OptionGroup var data: DataOptions

    @Option(help: .hidden) var registration: String?

    func run() async throws {
        if let stop = RecallSessions.activeStop(in: data.directory) {
            SessionLines.say("mcp", SessionLines.refused(stop))
            try? await Task.sleep(for: .seconds(1))
            throw ExitCode(EX_TEMPFAIL)
        }
        let queries: RecallQueries?
        do {
            queries = try ServerSetup.recordedQueries(dataDirectory: data.directory)
        } catch {
            FileHandle.standardError.write(Data("recall mcp: \(error)\n".utf8))
            throw ExitCode.failure
        }
        let state = queries == nil ? MissingHistory.line(in: data.directory) : "ready"
        FileHandle.standardError.write(Data("recall mcp: \(state) \(data.directory.path)\n".utf8))
        let activity = MCPActivity(
            dataDirectory: data.directory,
            registration: registration.flatMap(UUID.init(uuidString:))
        )
        let lease: SessionLease?
        do {
            lease = try RecallSessions.register(.mcp, in: data.directory)
        } catch {
            SessionLines.say("mcp", SessionLines.unregistered(error))
            lease = nil
        }
        defer { lease?.end() }
        let drain = MCPDrain {
            lease?.end()
            _exit(0)
        }
        lease?.onStop { stop in
            SessionLines.say("mcp", SessionLines.closing(stop))
            drain.stop(grace: SessionStop.grace)
        }
        guard let queries else {
            await MCPStdio.run(
                MCPServer(nothingRecordedIn: data.directory, activity: activity),
                drain: drain
            )
            return
        }
        await MCPStdio.run(
            MCPServer(queries: queries, activity: activity).forLocalStdio(),
            drain: drain
        )
    }
}
