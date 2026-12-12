import ArgumentParser
import Foundation
import RecallKit
import RecallStorage

struct DebugCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "debug",
        abstract: "Test hooks for a throwaway data folder (needs RECALL_TEST_HOOKS=1).",
        subcommands: [SimulateCommand.self, RowsCommand.self]
    )
}

struct TestHooksRefused: Error, CustomStringConvertible {
    var description: String
}

enum TestHooksGate {
    static func check(
        _ directory: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws {
        if let refusal = TestHooks.refusal(environment: environment, dataDirectory: directory) {
            throw TestHooksRefused(description: "Refused: \(refusal)")
        }
    }
}

struct SimulateCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "simulate",
        abstract: "Ask the running Recall.app to handle a simulated system transition."
    )

    @OptionGroup var data: DataOptions

    @Argument(help: "sleep, wake, lock, unlock, display-sleep or display-wake.")
    var transition: String

    func validate() throws {
        guard let event = SystemEvent(rawValue: transition), SystemEvent.simulatable.contains(event)
        else {
            let names = SystemEvent.simulatable.map(\.rawValue).joined(separator: ", ")
            throw ValidationError("Unknown transition \(transition). Use one of: \(names).")
        }
    }

    func run() throws {
        let directory = data.directory
        try TestHooksGate.check(directory)
        guard let event = SystemEvent(rawValue: transition) else { throw ExitCode.failure }
        switch try SimulationSender(dataDirectory: directory).send(event) {
        case .handled(let status):
            print("handled \(status.transitionLine ?? event.rawValue)")
            print(status.subsystemLine)
            if !status.away.isEmpty {
                print("away: \(status.away.joined(separator: ", "))")
            }
        case .refusedByApp(let reason):
            print("Recall.app refused \(reason)")
            throw ExitCode.failure
        case .appNotRunning:
            print("Recall.app is not running with \(directory.path).")
            throw ExitCode.failure
        case .noAnswer:
            print("Recall.app did not answer within 15 s.")
            throw ExitCode.failure
        }
    }
}

struct RowsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "rows",
        abstract: "Count moments, frames and audio clips stamped inside a time range."
    )

    @OptionGroup var data: DataOptions

    @Option(help: "Start of the range, ISO 8601 (for example 2026-12-05T10:00:00Z).")
    var from: String

    @Option(help: "End of the range, ISO 8601.")
    var to: String

    func run() throws {
        let directory = data.directory
        try TestHooksGate.check(directory)
        guard let start = try? Date(from, strategy: .iso8601),
            let end = try? Date(to, strategy: .iso8601), start < end
        else {
            throw ValidationError("--from and --to must be ISO 8601 times with --from first.")
        }
        guard let database = try RecallDatabase.openExisting(in: directory) else {
            print("moments 0, frames 0, audio clips 0")
            return
        }
        print(try RowsInRange.count(in: database, from: start, to: end).line)
    }
}
