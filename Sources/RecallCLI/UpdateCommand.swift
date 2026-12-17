import ArgumentParser
import Foundation
import RecallKit
import RecallServer

struct UpdateCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "update",
        abstract: "Run one supervised pass of an enrolled local update.",
        shouldDisplay: false,
        subcommands: [Run.self, Offer.self, Approve.self]
    )

    static func runner(_ directory: URL) throws -> UpdateRunner {
        guard
            let runner = UpdateRunner(
                info: Bundle.main.infoDictionary ?? [:],
                bundle: Bundle.main.bundleURL,
                dataDirectory: directory,
                probes: probes(directory)
            )
        else {
            print("This build is not enrolled for local updates.")
            throw ExitCode.failure
        }
        return runner
    }

    static func probes(_ directory: URL) -> UpdateRunner.Probes {
        probes {
            try ServerSetup.recordedQueries(dataDirectory: directory, hidingFromClaude: false)
        }
    }

    static func probes(
        _ queries: @escaping @Sendable () throws -> RecallQueries?
    ) -> UpdateRunner.Probes {
        UpdateRunner.Probes(
            search: { capture in
                guard let found = try? queries() else { return .pending }
                let since = ISO8601DateFormatter().string(from: capture)
                let page = try? found.timeline(QueryParameters(["since": since, "limit": "1"]))
                return page?.entries.isEmpty == false ? .passed : .pending
            },
            mcp: {
                guard let found = try? queries() else { return .pending }
                let server = MCPServer(queries: found)
                let request = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)
                let answer = Answer()
                let done = DispatchSemaphore(value: 0)
                Task.detached {
                    answer.set(await server.handle(request))
                    done.signal()
                }
                guard done.wait(timeout: .now() + 10) == .success, let reply = answer.value,
                    let object = try? JSONSerialization.jsonObject(with: reply) as? [String: Any]
                else { return .pending }
                let tools = (object["result"] as? [String: Any])?["tools"] as? [Any]
                return object["error"] == nil && tools?.isEmpty == false ? .passed : .failed
            }
        )
    }

    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Data?
        var value: Data? { lock.withLock { stored } }
        func set(_ data: Data?) { lock.withLock { stored = data } }
    }

    struct Run: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "run",
            abstract:
                "Offer the staged update for up to five minutes and switch once it is approved."
        )

        @OptionGroup var data: DataOptions

        func run() throws {
            let runner = try UpdateCommand.runner(data.directory)
            let report = runner.run(window: 300)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            print(String(decoding: try encoder.encode(report), as: UTF8.self))
        }
    }

    struct Offer: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "offer",
            abstract: "Print the update offer that a running `recall update run` is holding."
        )

        @OptionGroup var data: DataOptions

        func run() throws {
            guard let offer = try UpdateCommand.runner(data.directory).currentOffer() else {
                print("No update is on offer.")
                throw ExitCode.failure
            }
            print(
                "Update to \(offer.candidate.prefix(12)) is on offer. Approve with: "
                    + "recall update approve --offer \(offer.id.uuidString)"
            )
        }
    }

    struct Approve: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "approve",
            abstract: "Approve the exact update offer that `recall update offer` printed."
        )

        @OptionGroup var data: DataOptions
        @Option(help: "The offer ID printed by `recall update offer`.") var offer: String

        func run() throws {
            guard let id = UUID(uuidString: offer) else {
                throw ValidationError("--offer must be the ID printed by `recall update offer`.")
            }
            let runner = try UpdateCommand.runner(data.directory)
            do {
                let approved = try runner.approve(offer: id)
                print(
                    "Approved update to \(approved.candidate.prefix(12)). "
                        + "The waiting `recall update run` switches when recording is safe."
                )
            } catch {
                print("Not approved: the offer expired, changed or recording is not ready.")
                throw ExitCode.failure
            }
        }
    }
}
