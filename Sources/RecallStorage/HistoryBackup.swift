import CryptoKit
import Foundation
import RecallCore

public struct BackupReceipt: Equatable, Sendable {
    public var madeAt: Date
    public var bytes: Int64
    public var leftovers: [String] = []
}

public struct HistoryBackup: Sendable {
    public static let partBytes = 64 * 1024 * 1024

    let database: RecallDatabase
    let directory: URL
    let keys: RecoveryKeys
    let lockedKeys: Data
    let store: any BackupStore
    let partBytes: Int

    public init(
        database: RecallDatabase,
        dataDirectory: URL,
        keys: RecoveryKeys,
        lockedKeys: Data,
        store: any BackupStore,
        partBytes: Int = partBytes
    ) {
        precondition(partBytes > 0)
        self.database = database
        directory = dataDirectory
        self.keys = keys
        self.lockedKeys = lockedKeys
        self.store = store
        self.partBytes = partBytes
    }

    public func run(now: Date = Date()) async throws -> BackupReceipt {
        guard try RecoveryKeys.fingerprint(ofLocked: lockedKeys) == keys.fingerprint else {
            throw HistoryBackupError.keysDoNotMatch
        }
        let staging = try BackupStaging(in: directory)
        defer { staging.finish() }
        let settings = try readSettings()
        try database.keepSafetyCopy(key: keys.database, now: now)
        let (line, before) = try await ownLine()
        let names = BackupNames(owner: keys.fingerprint, line: line.id)
        let copy = staging.url(RecallDatabase.fileName)
        let schema = try database.copyForBackup(to: copy, key: keys.database)

        let keysName = names.keys(Self.identity(of: lockedKeys))
        if try await !holds(lockedKeys, as: keysName, in: before, staging: staging) {
            try await put(lockedKeys, as: keysName, through: staging)
        }
        let newest = try await newestNumber(in: before, names: names, staging: staging)
        let id = UUID()
        let position = try database.noteBackupStarted(id)
        var manifest = BackupManifest(
            id: id,
            line: line.id,
            number: max(newest + 1, position),
            madeAt: now,
            schema: schema,
            parts: [],
            settings: settings
        )
        let input = try FileHandle(forReadingFrom: copy)
        defer { try? input.close() }
        while let piece = try EncryptedFileStore.read(upTo: partBytes, from: input) {
            try Task.checkCancellation()
            try await put(
                piece,
                as: names.part(manifest.parts.count, of: id),
                through: staging
            )
            manifest.parts.append(
                .init(bytes: piece.count, sha256: Data(SHA256.hash(data: piece)))
            )
        }
        let sealed = try manifest.sealed(with: keys)
        try await put(sealed, as: names.manifest(id), through: staging)

        let after = try await store.list()
        guard holdsEveryPart(of: manifest, names: names, in: after),
            try await holds(sealed, as: names.manifest(id), in: after, staging: staging),
            try await holds(lockedKeys, as: keysName, in: after, staging: staging)
        else { throw HistoryBackupError.incomplete }
        try database.noteBackupFinished(id)
        var receipt = BackupReceipt(madeAt: now, bytes: manifest.databaseBytes)
        receipt.leftovers = try await removeOwnBackups(except: id, names: names, in: after)
        receipt.leftovers += await remove(
            after.map(\.name).filter { names.holds($0, as: .keys) && $0 != keysName }
        )
        if let source = line.restoredFrom {
            let old = try await removeSource(source)
            if old.isEmpty { try database.forgetRestoredBackup() }
            receipt.leftovers += old
        }
        return receipt
    }

    private func ownLine() async throws -> (line: BackupLine, files: [BackupFile]) {
        let line = try database.backupLine()
        let names = BackupNames(owner: keys.fingerprint, line: line.id)
        let files = try await store.list()
        let mine = Set(try database.startedBackups())
        let stored = files.compactMap { names.backupID(ofManifest: $0.name) }
        guard mine.isSuperset(of: stored) else { return (try database.leaveSharedLine(), files) }
        return (line, files)
    }

    private func readSettings() throws -> Data? {
        let data: Data
        do {
            data = try Data(contentsOf: directory.appendingPathComponent(UserSettings.fileName))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        do {
            _ = try UserSettings.decode(from: data)
                .applied(to: RecallConfig(dataDirectory: directory))
        } catch {
            throw HistoryBackupError.settingsUnreadable
        }
        return data
    }

    private func put(_ data: Data, as name: String, through staging: BackupStaging) async throws {
        let file = try staging.write(data, to: "upload")
        defer { try? FileManager.default.removeItem(at: file) }
        try await store.put(file, as: name)
    }

    private func holds(
        _ data: Data,
        as name: String,
        in files: [BackupFile],
        staging: BackupStaging
    ) async throws -> Bool {
        let file = BackupFile(name: name, bytes: Int64(data.count))
        guard files.contains(file) else { return false }
        return try await staging.fetch(file, from: store, limit: file.bytes) == data
    }

    private func newestNumber(
        in files: [BackupFile],
        names: BackupNames,
        staging: BackupStaging
    ) async throws -> Int {
        var manifests: [BackupManifest] = []
        for file in files where names.backupID(ofManifest: file.name) != nil {
            do {
                let data = try await staging.fetch(
                    file,
                    from: store,
                    limit: BackupManifest.largestFile
                )
                manifests.append(try BackupManifest.open(data, with: keys))
            } catch HistoryBackupError.damaged {
                continue
            }
        }
        let started = try database.startedBackups()
        let complete = manifests.filter { holdsEveryPart(of: $0, names: names, in: files) }
        let withManifest = Set(files.compactMap { names.backupID(ofManifest: $0.name) })
        let best = complete.max { $0.number < $1.number }?.id
        if let best { try database.noteBackupFinished(best) }
        let kept =
            best
            ?? started.last(where: withManifest.contains)
        guard try await removeOwnBackups(except: kept, names: names, in: files).isEmpty else {
            throw HistoryBackupError.cannotRemoveOldFiles
        }
        return manifests.map(\.number).max() ?? 0
    }

    private func holdsEveryPart(
        of manifest: BackupManifest,
        names: BackupNames,
        in files: [BackupFile]
    ) -> Bool {
        let held = Set(files.filter { $0.name.hasPrefix(names.backup(manifest.id)) })
        return manifest.parts.enumerated().allSatisfy { index, part in
            held.contains(
                BackupFile(name: names.part(index, of: manifest.id), bytes: Int64(part.bytes))
            )
        }
    }

    private func removeOwnBackups(
        except kept: UUID?,
        names: BackupNames,
        in files: [BackupFile]
    ) async throws -> [String] {
        let started = Set(try database.startedBackups())
        let old = Dictionary(grouping: files.map(\.name)) { name in
            started.first { $0 != kept && name.hasPrefix(names.backup($0)) }
        }
        let leftovers = await remove(old.filter { $0.key != nil }.flatMap(\.value))
        if leftovers.isEmpty {
            try database.forgetBackups(except: started.subtracting(old.keys.compactMap { $0 }))
        }
        return leftovers
    }

    private func removeSource(_ source: BackupLine.Source) async throws -> [String] {
        let names = BackupNames(owner: keys.fingerprint, line: source.line)
        let history = try await store.list().map(\.name).filter {
            $0.hasPrefix(names.backup(source.backup))
        }
        let leftovers = await remove(history)
        guard leftovers.isEmpty else { return leftovers }
        let rest = try await store.list().map(\.name).filter { $0.hasPrefix(names.base) }
        guard !rest.contains(where: { names.holds($0, as: .history) }) else { return [] }
        return await remove(rest)
    }

    private func remove(_ names: [String]) async -> [String] {
        let manifests = names.filter { $0.hasSuffix("/" + BackupNames.manifestName) }
        var leftovers: [String] = []
        for name in manifests + names.filter({ !manifests.contains($0) }) {
            do {
                try await store.delete(name)
            } catch {
                leftovers.append(name)
            }
        }
        return leftovers
    }

    private static func identity(of data: Data) -> UUID {
        let bytes = Array(SHA256.hash(data: data).prefix(16))
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }
}
