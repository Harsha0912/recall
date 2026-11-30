import ArgumentParser
import Foundation
import RecallKeychain
import RecallStorage

/// `recall audio record` and `recall audio export`: manual checks of audio
/// capture. The app records audio by itself; these exist so a person can
/// see the recorder work from a terminal and listen to what it saved.
struct AudioCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "audio",
        abstract: "Record a short audio test, or export a saved clip to listen to.",
        subcommands: [AudioRecordCommand.self, AudioExportCommand.self]
    )
}

/// The `--keychain-service` option of the audio commands.
///
/// Recording into a throwaway `--data-dir` would still make a media key in
/// your real Keychain item. Passing another service name keeps test keys
/// apart from the ones your real recordings use.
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

/// Runs async work from a synchronous command and waits for it.
///
/// The main run loop keeps turning while it waits, so system notifications
/// that the recorder listens for still arrive.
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

/// Holds one result, set from another thread.
private final class ResultBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Result<Value, any Error>?

    var result: Result<Value, any Error>? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
