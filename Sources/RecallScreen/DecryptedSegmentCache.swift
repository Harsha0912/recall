import Foundation
import RecallStorage

public actor DecryptedSegmentCache {
    public struct Lease: Sendable {
        let id: UInt64
        let plaintext: Task<URL, any Error>
    }

    private struct Entry {
        let file: String
        let plaintext: Task<URL, any Error>
        let recording: RemovalWatch?
        var leases: Int
        var isCurrent: Bool
        var failed = false
    }

    private var entries: [UInt64: Entry] = [:]
    private var currentID: UInt64?
    private var nextID: UInt64 = 0
    private let idleLifetime: Duration

    public init(idleLifetime: Duration = .seconds(30)) {
        self.idleLifetime = idleLifetime
    }

    func acquire(_ file: String, from files: EncryptedFileStore) async -> Lease {
        if let id = currentID, var entry = entries[id], entry.file == file {
            entry.leases += 1
            entries[id] = entry
            return Lease(id: id, plaintext: entry.plaintext)
        }
        let reusable = entries.first {
            $0.value.file == file && !$0.value.failed && $0.value.recording != nil
        }
        if let id = reusable?.key, var entry = entries[id] {
            let retired = retireCurrent()
            entry.leases += 1
            entry.isCurrent = true
            entries[id] = entry
            currentID = id
            await delete(retired)
            return Lease(id: id, plaintext: entry.plaintext)
        }
        let retired = retireCurrent()
        nextID += 1
        let id = nextID
        let recording = (try? files.folder.url(for: file)).flatMap { url in
            RemovalWatch(url) { [weak self] in
                Task { await self?.recordingWasRemoved(id) }
            }
        }
        let plaintext = Task.detached { try files.decryptToTemporaryFile(file) }
        entries[id] = Entry(
            file: file,
            plaintext: plaintext,
            recording: recording,
            leases: 1,
            isCurrent: recording != nil
        )
        currentID = recording == nil ? nil : id
        let lease = Lease(id: id, plaintext: plaintext)
        await delete(retired)
        return lease
    }

    func release(_ lease: Lease, failed: Bool) async {
        guard var entry = entries[lease.id] else { return }
        entry.leases -= 1
        entry.failed = entry.failed || failed
        entries[lease.id] = entry
        if failed && currentID == lease.id {
            await delete(retireCurrent())
        } else {
            await delete(removeIfUnused(lease.id))
        }
        if entry.leases <= 0, currentID == lease.id {
            scheduleExpiry(lease.id)
        }
    }

    public func clear() async {
        await delete(retireCurrent())
    }

    public func deleteAll() async {
        let all = Array(entries.values)
        entries = [:]
        currentID = nil
        for entry in all {
            await delete(entry)
        }
    }

    private func recordingWasRemoved(_ id: UInt64) async {
        if currentID == id { currentID = nil }
        guard var entry = entries[id] else { return }
        entry.isCurrent = false
        entry.failed = true
        entries[id] = entry
        await delete(entry)
        entries[id] = nil
    }

    var plaintextCount: Int {
        entries.count
    }

    private func scheduleExpiry(_ id: UInt64) {
        let lifetime = idleLifetime
        Task {
            try? await Task.sleep(for: lifetime)
            await self.expire(id)
        }
    }

    private func expire(_ id: UInt64) async {
        guard currentID == id, entries[id]?.leases == 0 else { return }
        await delete(retireCurrent())
    }

    private func retireCurrent() -> Entry? {
        guard let id = currentID else { return nil }
        currentID = nil
        entries[id]?.isCurrent = false
        return removeIfUnused(id)
    }

    private func removeIfUnused(_ id: UInt64) -> Entry? {
        guard let entry = entries[id], !entry.isCurrent, entry.leases <= 0 else { return nil }
        entries[id] = nil
        return entry
    }

    private func delete(_ entry: Entry?) async {
        guard let entry, let url = try? await entry.plaintext.value else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
