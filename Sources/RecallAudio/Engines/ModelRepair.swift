import Darwin
import Foundation
import RecallStorage

struct ModelRepair: Sendable {
    static let workName = ".recall-new-speech-model"
    static let room: Int64 = 2_000_000_000
    static let copyLifetime: TimeInterval = 86_400

    enum Trouble: Error, LocalizedError {
        case noRoom, busy, incomplete

        var errorDescription: String? {
            switch self {
            case .noRoom:
                "It needs 2 GB of free space."
            case .busy:
                "Another Recall is already downloading one."
            case .incomplete: "The download is incomplete."
            }
        }
    }

    let folder: URL
    let parts: Set<String>
    var isWhole: @Sendable (URL) -> Bool
    var download: @Sendable (URL) async throws -> Void
    var check: @Sendable (URL) async throws -> Void
    var freeSpace: @Sendable (URL) -> Int64? = { RecallDatabase.freeSpace(at: $0) }
    var now: @Sendable () -> Date = { Date() }

    private var place: URL { folder.resolvingSymlinksInPath() }
    private var parent: URL { place.deletingLastPathComponent() }
    private var work: URL { parent.appendingPathComponent(Self.workName, isDirectory: true) }
    private var finished: URL { work.appendingPathComponent("finished") }

    func run() async throws {
        guard let lock = try ProcessLock.speechModel.take(in: parent) else { throw Trouble.busy }
        defer { lock.release() }
        let copy = work.appendingPathComponent(folder.lastPathComponent, isDirectory: true)
        if !Self.isThere(finished) || !isWhole(copy) { try await fetch(copy) }
        do {
            try await check(copy)
        } catch {
            if finishedIsOld { try? FileManager.default.removeItem(at: work) }
            throw error
        }
        for part in parts.sorted() { try put(part, from: copy) }
        removeCopy()
    }

    private var finishedIsOld: Bool {
        let values = try? FileManager.default.attributesOfItem(atPath: finished.path)
        guard let made = values?[.creationDate] as? Date else { return false }
        return abs(now().timeIntervalSince(made)) > Self.copyLifetime
    }

    private func fetch(_ copy: URL) async throws {
        guard let free = freeSpace(parent), free >= Self.room - Self.size(of: work) else {
            throw Trouble.noRoom
        }
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        if Self.isThere(finished) { try FileManager.default.removeItem(at: finished) }
        try await download(copy)
        guard isWhole(copy) else { throw Trouble.incomplete }
        try Data().write(to: finished)
    }

    func tidy() {
        guard Self.isThere(work),
            let lock = try? ProcessLock.speechModel.take(in: parent)
        else { return }
        defer { lock.release() }
        removeCopy()
    }

    private func removeCopy() {
        try? FileManager.default.removeItem(at: finished)
        try? FileManager.default.removeItem(at: work)
    }

    private func put(_ part: String, from copy: URL) throws {
        let fresh = copy.appendingPathComponent(part)
        let moving = work.appendingPathComponent("moving")
        let old = place.appendingPathComponent(part)
        if Self.isThere(moving) { try FileManager.default.removeItem(at: moving) }
        try Self.rename(fresh, to: moving, RENAME_EXCL)
        do {
            try Self.rename(moving, to: old, Self.isThere(old) ? RENAME_SWAP : RENAME_EXCL)
        } catch {
            try? Self.rename(moving, to: fresh, RENAME_EXCL)
            throw error
        }
    }

    private static func isThere(_ item: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: item.path)) != nil
    }

    private static func size(of folder: URL) -> Int64 {
        let names = (try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? []
        return names.reduce(0) { sum, name in
            let path = folder.appendingPathComponent(name).path
            let values = try? FileManager.default.attributesOfItem(atPath: path)
            return sum + ((values?[.size] as? NSNumber)?.int64Value ?? 0)
        }
    }

    private static func rename(_ from: URL, to: URL, _ flags: Int32) throws {
        guard renamex_np(from.path, to.path, UInt32(flags)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
