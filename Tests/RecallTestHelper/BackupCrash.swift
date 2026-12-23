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
    let countdown = StepCountdown(environment)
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
    backup.freeBytes = { _ in 1 << 40 }
    let file = dataDirectory.appendingPathComponent(RecallDatabase.fileName).path
    let size = try FileManager.default.attributesOfItem(atPath: file)[.size] as? Int ?? 0
    backup.reached = {
        switch countdown.passes($0.rawValue) {
        case .die: die()
        case .fillTheDisk: refuseFiles(largerThan: size / 2)
        case nil: break
        }
    }
    let job = backup
    try waitFor {
        if command == "back-up" {
            _ = try await job.run()
        } else {
            _ = try await job.turnOff()
        }
    }
}

func restoreHistory(
    in dataDirectory: URL,
    keyStore: FileKeyStore,
    environment: [String: String]
) throws {
    guard let store = environment["RECALL_TEST_STORE"],
        let text = environment["RECALL_TEST_CODE"]
    else { throw CocoaError(.fileNoSuchFile) }
    let code = try RecoveryCode(typed: text)
    let countdown = StepCountdown(environment)
    var restore = HistoryRestore(
        store: DyingStore(
            inner: FolderBackupStore(folder: URL(fileURLWithPath: store)),
            callsLeft: environment["RECALL_TEST_DIE_AT_CALL"].flatMap(Int.init)
        ),
        dataDirectory: dataDirectory,
        keyStore: keyStore
    )
    let reached: @Sendable (String) -> Void = { step in
        switch countdown.passes(step) {
        case .die: die()
        case .fillTheDisk: refuseFiles(largerThan: 0)
        case nil: break
        }
    }
    restore.reached = { reached($0.rawValue) }
    let job = restore
    reached("start")
    try waitFor { _ = try await job.run(code: code) }
}

private func waitFor(_ work: @escaping @Sendable () async throws -> Void) throws {
    let done = DispatchSemaphore(value: 0)
    let outcome = Outcome()
    Task.detached {
        do { try await work() } catch { outcome.error = error }
        done.signal()
    }
    done.wait()
    if let error = outcome.error { throw error }
}

private final class Outcome: @unchecked Sendable {
    var error: (any Error)?
}

private final class StepCountdown: @unchecked Sendable {
    enum Failure { case die, fillTheDisk }

    private let lock = NSLock()
    private let failure: Failure
    private let step: String?
    private var toSkip: Int

    init(_ environment: [String: String]) {
        let full = environment["RECALL_TEST_FULL_AT_STEP"]
        failure = full == nil ? .die : .fillTheDisk
        step = full ?? environment["RECALL_TEST_DIE_AT_STEP"]
        toSkip = environment["RECALL_TEST_SKIP_STEPS"].flatMap(Int.init) ?? 0
    }

    func passes(_ reached: String) -> Failure? {
        lock.withLock {
            guard reached == step, toSkip >= 0 else { return nil }
            toSkip -= 1
            return toSkip < 0 ? failure : nil
        }
    }
}

private func refuseFiles(largerThan bytes: Int) {
    signal(SIGXFSZ, SIG_IGN)
    var limit = rlimit()
    getrlimit(RLIMIT_FSIZE, &limit)
    limit.rlim_cur = rlim_t(bytes)
    if setrlimit(RLIMIT_FSIZE, &limit) != 0 { die() }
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
