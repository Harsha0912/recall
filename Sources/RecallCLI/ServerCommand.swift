import ArgumentParser
import Foundation
import RecallCore
import RecallKeychain
import RecallKit
import RecallServer
import RecallStorage

/// `recall server run`, `recall server token` and `recall server rotate-token`.
struct ServerCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "server",
        abstract: "Run the local REST and MCP server, or find its token.",
        subcommands: [RunCommand.self, TokenCommand.self, RotateTokenCommand.self]
    )

    /// Runs the server in the foreground until Control-C, even when
    /// `server.enabled` is off, so you can try it without changing settings.
    struct RunCommand: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "run",
            abstract: "Run the server in this terminal until you press Control-C."
        )

        @OptionGroup var data: DataOptions

        @Option(help: "Port on 127.0.0.1. Defaults to server.port in config.json, then 3939.")
        var port: Int?

        func run() throws {
            let config = try ConfigFile.load(dataDirectory: data.directory)
            let chosen = try ServerSetup.port(port, config: config)
            let server = try ServerSetup.server(dataDirectory: data.directory, config: config)
            let tokenPath = ServerToken(dataDirectory: data.directory).fileURL.path
            Task {
                do {
                    let bound = try await server.start(port: UInt16(chosen))
                    print("Listening on http://\(RecallServer.bindAddress):\(bound)")
                    print("Token file: \(tokenPath)")
                    print("Control-C stops.")
                } catch {
                    FileHandle.standardError.write(Data("\(error)\n".utf8))
                    Foundation.exit(1)
                }
                fflush(stdout)
            }
            // The server answers on background queues; this keeps the
            // process alive until Control-C.
            dispatchMain()
        }
    }

    /// Prints where the token file is, and with `--show` the token itself.
    struct TokenCommand: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "token",
            abstract: "Print the path of the server token file (--show prints the token)."
        )

        @OptionGroup var data: DataOptions

        @Flag(help: "Print the token itself. Anyone who sees it can read your history.")
        var show = false

        func run() throws {
            let token = ServerToken(dataDirectory: data.directory)
            guard show else {
                print(token.fileURL.path)
                return
            }
            print(try token.loadOrCreate())
        }
    }

    /// Makes a new token. Clients that used the old one get 401 at once.
    struct RotateTokenCommand: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "rotate-token",
            abstract: "Replace the server token with a new random one."
        )

        @OptionGroup var data: DataOptions

        func run() throws {
            let token = ServerToken(dataDirectory: data.directory)
            try token.rotate()
            print("New token saved in \(token.fileURL.path).")
            print("Update any MCP client or script that sends the old one.")
        }
    }
}

/// The parts `recall server run`, `recall ui` and `recall mcp` share.
enum ServerSetup {
    /// `--port`, or `server.port` from config.json, then 3939.
    static func port(_ flag: Int?, config: RecallConfig) throws -> Int {
        let chosen = flag ?? config.server.resolvedPort
        guard ServerSettings.portRange.contains(chosen) else {
            throw ValidationError("--port must be from 1024 to 65535.")
        }
        return chosen
    }

    /// The HTTP server over the existing database, not yet started.
    static func server(dataDirectory: URL, config: RecallConfig) throws -> HTTPServer {
        HTTPServer(
            queries: try queries(dataDirectory: dataDirectory),
            dataDirectory: dataDirectory,
            allowedOrigins: config.server.allowedOrigins ?? []
        )
    }

    /// The same search as `recall search` over the existing database. Never
    /// creates a database: a server with nothing to serve is a mistake worth
    /// saying out loud. Never downloads a model either.
    static func queries(dataDirectory: URL) throws -> RecallQueries {
        guard let database = try RecallDatabase.openExisting(in: dataDirectory) else {
            throw ValidationError(
                "No recordings yet in \(dataDirectory.path). "
                    + "Start Recall.app, or run `recall capture --once`, first."
            )
        }
        return RecallQueries(
            database: database,
            searcher: ServiceSearch.installed(database: database, dataDirectory: dataDirectory),
            control: RecordingControl(dataDirectory: dataDirectory),
            dataDirectory: dataDirectory,
            mediaFiles: LazyMediaFiles(dataDirectory: dataDirectory, keyStore: KeychainKeyStore())
        )
    }
}
