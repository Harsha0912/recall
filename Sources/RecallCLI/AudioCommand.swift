import ArgumentParser
import Foundation
import RecallKeychain
import RecallStorage

struct AudioCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "audio",
        abstract: "Record a short audio test, or export a saved clip to listen to.",
        subcommands: [AudioRecordCommand.self, AudioExportCommand.self]
    )
}

struct KeychainOptions: ParsableArguments {
    @Option(
        help: ArgumentHelp(
            "Keychain service that holds the keys. Change it only to test with throwaway keys.",
            valueName: "name"
        )
    )
    var keychainService = KeychainKeyStore.defaultService

    var keyStore: KeychainKeyStore {
        KeychainKeyStore(service: keychainService)
    }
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
