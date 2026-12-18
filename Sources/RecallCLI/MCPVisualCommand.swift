import ArgumentParser
import Darwin
import Foundation
import RecallKit

struct MCPVisualCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp-visual",
        abstract: "Connect an AI assistant to the running Recall app for approved screen images."
    )

    @OptionGroup var data: DataOptions

    @Option(help: .hidden) var registration: String?

    func run() throws {
        let selector = registration.flatMap(UUID.init(uuidString:))
        guard registration == nil || selector != nil else {
            throw ValidationError("--registration must be a UUID.")
        }
        signal(SIGPIPE, SIG_IGN)
        let policy: PeerPolicy
        do {
            policy = try PeerPolicy.recall()
        } catch {
            throw failure("this copy of Recall is not signed, so it cannot share screen images.")
        }
        switch PeerRelay.run(dataDirectory: data.directory, registration: selector, policy: policy)
        {
        case .clientClosed:
            return
        case .recallClosed:
            throw failure("Recall ended this connection.")
        case .refused(.unavailable):
            throw failure("screen sharing is off, or Recall is not running.")
        case .refused:
            throw failure("Recall refused this connection.")
        }
    }

    private func failure(_ message: String) -> ExitCode {
        FileHandle.standardError.write(Data("recall mcp-visual: \(message)\n".utf8))
        return .failure
    }
}
