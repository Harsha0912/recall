import Foundation
import RecallDrive
import RecallStorage

public enum FullBackupError: Error, Equatable, Sendable, CustomStringConvertible {
    case off
    case alreadyOn
    case turningOff
    case otherAccount
    case restoredFromElsewhere
    case unreadableSettings
    case driveNearlyFull(needed: Int64, free: Int64)

    public var description: String {
        switch self {
        case .off: "The full backup is off."
        case .alreadyOn: "The full backup is already on."
        case .turningOff: "Recall is still removing the last backup from Google Drive."
        case .otherAccount:
            "The full backup is in another Google account. Sign in to that one again."
        case .restoredFromElsewhere:
            "This history was restored from a backup that is not in this Google account. Sign in "
                + "to the account it came from, or leave that backup behind."
        case .unreadableSettings:
            "Recall can't read its backup settings. In Settings → Storage, turn Back Up Everything "
                + "off, then on again."
        case .driveNearlyFull(let needed, let free):
            "Google Drive needs \(Bytes.text(needed)) free for the full backup "
                + "and has \(Bytes.text(free))."
        }
    }
}

public struct FullBackup: Sendable {
    public typealias Connect = @Sendable () async -> DriveClient

    let database: RecallDatabase
    let dataDirectory: URL
    let keys: RecoveryKeys
    let connect: Connect
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    public init(
        database: RecallDatabase,
        dataDirectory: URL,
        keys: RecoveryKeys,
        connect: @escaping Connect
    ) {
        self.database = database
        self.dataDirectory = dataDirectory
        self.keys = keys
        self.connect = connect
    }

    public func turnOn(
        code: RecoveryCode,
        now: Date = Date(),
        leavingOldBackup: Bool = false
    ) async throws {
        guard !FullBackupState.isUnreadable(in: dataDirectory) else {
            throw FullBackupError.unreadableSettings
        }
        let account = try await connect().account().id
        let locked = try keys.locked(with: code)
        try FullBackupState.change(in: dataDirectory) { state in
            if let state {
                throw state.isTurningOff ? FullBackupError.turningOff : .alreadyOn
            }
            if let backup = try database.restoredBackup(),
                RestoredBackup.load(in: dataDirectory)
                    != RestoredBackup(account: account, backup: backup)
            {
                guard leavingOldBackup else { throw FullBackupError.restoredFromElsewhere }
                try database.forgetRestoredBackup()
            }
            state = FullBackupState(account: account, lockedKeys: locked, turnedOnAt: now)
        }
    }

    public static func askForBackup(in dataDirectory: URL) throws {
        try FullBackupState.change(in: dataDirectory) { state in
            state?.isAskedFor = true
            state?.failedAt = nil
        }
    }

    public func isDue(now: Date = Date()) throws -> Bool {
        guard let state = try FullBackupState.load(in: dataDirectory) else { return false }
        return state.isDue(
            now: now,
            hasNewDeletions: try database.hasDeletionsNewerThanLastBackup()
        )
    }

    @discardableResult
    public func run(now: Date = Date()) async throws -> BackupReceipt {
        let state = try activeState()
        do {
            let store = store(state, try await signIn(as: state))
            let receipt = try await run(backup(state, store), now: now)
            try change(state) { state in
                state.lastFinishedAt = now
                state.failedAt = nil
                state.problem = nil
                state.isAskedFor = nil
            }
            await noteRoom(in: store, for: state)
            return receipt
        } catch {
            try? change(state) { state in
                state.failedAt = now
                state.problem = Self.plainText(error)
                if Self.isFull(error) { state.driveIsNearlyFull = true }
            }
            throw error
        }
    }

    private func run(_ backup: HistoryBackup, now: Date) async throws -> BackupReceipt {
        do {
            return try await backup.run(now: now)
        } catch {
            if Self.isFull(error) { try? await backup.removeUnfinished() }
            throw error
        }
    }

    private func change(
        _ started: FullBackupState,
        _ body: (inout FullBackupState) -> Void
    ) throws {
        try FullBackupState.change(in: dataDirectory) { state in
            guard var changed = state, changed.id == started.id else { return }
            body(&changed)
            state = changed
        }
    }

    private static func isFull(_ error: any Error) -> Bool {
        switch error {
        case DriveError.driveFull, FullBackupError.driveNearlyFull: true
        default: false
        }
    }

    public static func plainText(_ error: any Error) -> String {
        switch error {
        case let error as FullBackupError: error.description
        case let error as DriveError: error.description
        case let error as HistoryBackupError: error.description
        case let error as RecoveryKeysError: error.description
        case is URLError: "Recall could not reach Google Drive."
        default: "Recall could not finish. Something went wrong on this Mac."
        }
    }

    public func sendDeletions() async throws {
        guard let state = try FullBackupState.load(in: dataDirectory), !state.isTurningOff,
            try database.hasDeletionsWaitingForBackup()
        else { return }
        let drive = try await signIn(as: state)
        try await backup(state, store(state, drive)).sendDeletions()
    }

    public func turnOff(evenIfNotFound: Bool = false) async throws -> Int {
        guard let state = try startTurningOff() else { return 0 }
        let drive = try await signIn(as: state, retries: false)
        let backup = backup(state, store(state, drive, isTurningOff: true))
        let left = try await onceTheRunningBackupStops {
            try await backup.turnOff(evenIfNotFound: evenIfNotFound)
        }
        try finishTurningOff(state)
        return left
    }

    public func turnOffWithoutRemoving() async throws {
        guard let state = try startTurningOff() else { return }
        let backup = backup(state, store(state, await connect(), isTurningOff: true))
        try await onceTheRunningBackupStops {
            try backup.turnOffWithoutRemoving {
                try requireUnchanged(state, isTurningOff: true)
            }
        }
        try finishTurningOff(state)
    }

    public func turnOffUnreadable() async throws {
        let store = DriveBackupStore(drive: await connect(), account: "")
        let backup = HistoryBackup(
            database: database,
            dataDirectory: dataDirectory,
            keys: keys,
            lockedKeys: Data(),
            store: store
        )
        try await onceTheRunningBackupStops {
            try backup.turnOffWithoutRemoving {
                guard FullBackupState.isUnreadable(in: dataDirectory) else {
                    throw FullBackupError.alreadyOn
                }
            }
        }
        try FullBackupState.removeUnreadable(in: dataDirectory)
    }

    private func startTurningOff() throws -> FullBackupState? {
        try FullBackupState.change(in: dataDirectory) { state in
            state?.isTurningOff = true
            return state
        }
    }

    private func finishTurningOff(_ started: FullBackupState) throws {
        try FullBackupState.change(in: dataDirectory) { state in
            if state?.id == started.id { state = nil }
        }
    }

    private func onceTheRunningBackupStops<Value>(_ work: () async throws -> Value) async throws
        -> Value
    {
        for _ in 0..<120 {
            do {
                return try await work()
            } catch HistoryBackupError.anotherIsRunning {
                try await Task.sleep(for: .milliseconds(250))
            }
        }
        return try await work()
    }

    private func activeState() throws -> FullBackupState {
        guard let state = try FullBackupState.load(in: dataDirectory) else {
            throw FullBackupError.off
        }
        guard !state.isTurningOff else { throw FullBackupError.turningOff }
        return state
    }

    private func noteRoom(in store: DriveBackupStore, for state: FullBackupState) async {
        do {
            let free = try await store.freeBytes()
            try change(state) { state in
                state.driveIsNearlyFull = free.map { $0 < databaseBytes() * 2 } ?? false
            }
        } catch {
            return
        }
    }

    private func signIn(as state: FullBackupState, retries: Bool = true) async throws
        -> DriveClient
    {
        let drive = await connect()
        let account = try await retries ? self.account(in: drive) : drive.account()
        guard account.id == state.account else { throw FullBackupError.otherAccount }
        return drive
    }

    private func account(in drive: DriveClient) async throws -> DriveAccount {
        for wait in DriveBackupStore.waits {
            do {
                return try await drive.account()
            } catch  where DriveBackupStore.isPassing(error) {
                try Task.checkCancellation()
                try await sleep(wait)
            }
        }
        return try await drive.account()
    }

    private func store(
        _ state: FullBackupState,
        _ drive: DriveClient,
        isTurningOff: Bool = false
    ) -> DriveBackupStore {
        DriveBackupStore(
            drive: drive,
            account: state.account,
            mayContinue: { try requireUnchanged(state, isTurningOff: isTurningOff) },
            sleep: sleep
        )
    }

    private func requireUnchanged(_ started: FullBackupState, isTurningOff: Bool) throws {
        guard let now = try FullBackupState.load(in: dataDirectory), now.id == started.id else {
            throw FullBackupError.off
        }
        guard now.isTurningOff == isTurningOff else { throw FullBackupError.turningOff }
    }

    private func backup(_ state: FullBackupState, _ store: DriveBackupStore) -> HistoryBackup {
        HistoryBackup(
            database: database,
            dataDirectory: dataDirectory,
            keys: keys,
            lockedKeys: state.lockedKeys,
            store: store
        )
    }

    func databaseBytes() -> Int64 { database.storedBytes() }
}

public struct FullRestore: Sendable {
    let dataDirectory: URL
    let keyStore: any KeyStore & Sendable
    let connect: FullBackup.Connect
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    var reached: @Sendable (HistoryRestore.Step) throws -> Void = { _ in }

    public init(
        dataDirectory: URL,
        keyStore: any KeyStore & Sendable,
        connect: @escaping FullBackup.Connect
    ) {
        self.dataDirectory = dataDirectory
        self.keyStore = keyStore
        self.connect = connect
    }

    public func choices(code: RecoveryCode) async throws -> [BackupChoice] {
        try await restore().choices(code: code)
    }

    public func run(code: RecoveryCode, choosing choice: UUID? = nil) async throws
        -> RestoredHistory
    {
        let restored = try await restore().run(code: code, choosing: choice)
        if GoogleDriveSwitch.isOn(in: dataDirectory) {
            try GoogleDriveSwitch.set(true, in: dataDirectory)
        }
        return restored
    }

    private func restore() async throws -> HistoryRestore {
        let drive = await connect()
        let account = try await drive.account().id
        var restore = HistoryRestore(
            store: DriveBackupStore(drive: drive, account: account, sleep: sleep),
            dataDirectory: dataDirectory,
            keyStore: keyStore
        )
        restore.reached = reached
        restore.placing = { [dataDirectory] database, backup, place in
            try RestoredBackup(account: account, backup: backup).save(in: dataDirectory)
            try GoogleDriveSwitch.turnOn(whenPlaced: database, in: dataDirectory)
            try FullBackupState.forget(in: dataDirectory)
            try place()
        }
        return restore
    }
}
