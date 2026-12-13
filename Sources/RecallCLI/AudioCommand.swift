import ArgumentParser
import Foundation

struct AudioCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "audio",
        abstract: "Record a short audio test, or export a saved clip to listen to.",
        subcommands: [AudioRecordCommand.self, AudioExportCommand.self]
    )
}

enum Blocking {
    static func run<Value: Sendable>(
        _ work: @escaping @Sendable () async throws -> Value
    ) throws -> Value {
        let box = ResultBox<Value>()
        Task {
            do {
                box.result = .success(try await work())
            } catch {
                box.result = .failure(error)
            }
        }
        while true {
            if let result = box.result {
                return try result.get()
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
    }
}

private final class ResultBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Result<Value, any Error>?

    var result: Result<Value, any Error>? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
