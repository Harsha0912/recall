import AppKit
import ArgumentParser
import Foundation
import RecallCore
import RecallKit
import RecallServer

struct UICommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ui",
        abstract: "Open the search page in your browser."
    )

    @OptionGroup var data: DataOptions

    @Flag(help: "Run a server in this terminal until Control-C, and open the page.")
    var serve = false

    @Option(help: "Port for --serve. Defaults to server.port in config.json, then 3939.")
    var port: Int?

    @Flag(help: "Print the one-time link instead of opening the browser.")
    var noOpen = false

    func run() async throws {
        let config = try ConfigFile.load(dataDirectory: data.directory)
        if serve {
            try await serveAndOpen(config: config)
        }
        guard config.server.isEnabled else {
            print(Self.serverOffMessage)
            throw ExitCode.failure
        }
        let token = try ServerToken(dataDirectory: data.directory).read()
        guard let token else {
            print("No server token yet. Start Recall.app with the server on, then try again.")
            throw ExitCode.failure
        }
        let link = try await SearchPageLink.request(port: config.server.resolvedPort, token: token)
        show(link)
    }

    static let serverOffMessage = """
        The local server is off, so there is nothing to open.
        Turn it on in config.json (`recall config path` prints where it is):

            {"server": {"enabled": true}}

        then quit and reopen Recall.app. Or run `recall ui --serve` to start
        a server in this terminal until you press Control-C.
        """

    private func serveAndOpen(config: RecallConfig) async throws -> Never {
        let chosen = try ServerSetup.port(port, config: config)
        let server = try ServerSetup.server(dataDirectory: data.directory, config: config)
        let signals = ServerSetup.stopOnSignals(server)
        let bound = try await server.start(port: UInt16(chosen))
        print("Listening on http://\(RecallServer.bindAddress):\(bound)")
        if let link = try server.searchPageURL() {
            show(link)
        }
        print("Control-C stops.")
        fflush(stdout)
        while true {
            try await Task.sleep(for: .seconds(3_600))
            withExtendedLifetime(signals) {}
        }
    }

    private func show(_ link: URL) {
        if noOpen {
            print("Open this within two minutes; it works once:")
            print(link.absoluteString)
        } else if NSWorkspace.shared.open(link) {
            print("Opened the search page in your browser.")
        } else {
            print("Could not open a browser. Open this within two minutes:")
            print(link.absoluteString)
        }
    }
}
