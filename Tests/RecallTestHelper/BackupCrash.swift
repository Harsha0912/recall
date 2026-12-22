import Foundation
import RecallCore
import RecallStorage

func backUpOrTurnOff(
    _ command: String,
    in dataDirectory: URL,
    keyStore: FileKeyStore,
    environment: [String: String]
) throws {
    guard let store = environment["RECALL_TEST_STORE"],
        let locked = environment["RECALL_TEST_LOCKED_KEYS"]
    else { throw CocoaError(.fileNoSuchFile) }
    let step = environment["RECALL_TEST_DIE_AT_STEP"]
    let call = environment["RECALL_TEST_DIE_AT_CALL"].flatMap(Int.init)
    let database = try RecallDatabase.open(in: dataDirectory, keyStore: keyStore)
    let pin = try database.pins.insert(Pin(time: .distantFuture, app: "Helper", title: "Gone"))
    _ = try database.pins.delete(from: pin.time.addingTimeInterval(-1), to: .distantFuture + 1)
    var backup = HistoryBackup(
        database: database,
        dataDirectory: dataDirectory,
        keys: try RecoveryKeys(from: keyStore),
        lockedKeys: try Data(contentsOf: URL(fileURLWithPath: locked)),
        store: DyingStore(
            inner: FolderBackupStore(folder: URL(fileURLWithPath: store)),
            callsLeft: call
        ),
        partBytes: 100_000
    )
    backup.reached = { if $0.rawValue == step { die() } }
    let job = backup
    let done = DispatchSemaphore(value: 0)
    let outcome = Outcome()
    Task.detached {
        do {
            if command == "back-up" {
                _ = try await job.run()
            } else {
                _ = try await job.turnOff()
            }
        } catch {
            outcome.error = error
        }
        done.signal()
    }
    done.wait()
    if let error = outcome.error { throw error }
}

private final class Outcome: @unchecked Sendable {
    var error: (any Error)?
}

private func die() {
    kill(getpid(), SIGKILL)
    while true { pause() }
}

private actor DyingStore: BackupStore {
    let inner: FolderBackupStore
    private var callsLeft: Int?

    init(inner: FolderBackupStore, callsLeft: Int?) {
        self.inner = inner
        self.callsLeft = callsLeft
    }

    private func spend() {
        guard let left = callsLeft else { return }
        if left == 0 { die() }
        callsLeft = left - 1
    }

    func list() async throws -> [BackupFile] {
        spend()
        return try await inner.list()
    }

    func put(_ file: URL, as name: String) async throws {
        spend()
        try await inner.put(file, as: name)
    }

    func get(_ name: String, to destination: URL) async throws {
        spend()
        try await inner.get(name, to: destination)
    }

    func delete(_ name: String) async throws {
        spend()
        try await inner.delete(name)
    }
}
