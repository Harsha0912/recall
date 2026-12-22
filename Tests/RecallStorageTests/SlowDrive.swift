import Foundation
import SQLCipher
import Testing

@testable import RecallStorage

final class SlowDrive: @unchecked Sendable {
    enum Part: Hashable {
        case database
        case journal
    }

    private let folder: String
    private let condition = NSCondition()
    private var waits: [Part: TimeInterval] = [:]
    private var failures: [Part: Int32] = [:]
    private var held: Set<Part> = []
    private var stuck: Set<Part> = []
    private var flushes: [Part: Int] = [:]
    private var failed = 0

    init(folder: URL) throws {
        self.folder = folder.path
        try #require(SlowDriveHooks.installed)
        SlowDriveHooks.add(self, folder: self.folder)
    }

    func remove() {
        condition.withLock {
            held = []
            condition.broadcast()
        }
        SlowDriveHooks.remove(folder: folder)
    }

    func take(_ seconds: TimeInterval, for part: Part) {
        condition.withLock { waits[part] = seconds }
    }

    func fail(_ part: Part, with code: Int32?) {
        condition.withLock { failures[part] = code }
    }

    func hold(_ part: Part) {
        condition.withLock { _ = held.insert(part) }
    }

    func release(_ part: Part) {
        condition.withLock {
            held.remove(part)
            condition.broadcast()
        }
    }

    func waitUntilStuck(_ part: Part) async throws -> Bool {
        for _ in 0..<3_000 {
            if isStuck(part) { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return isStuck(part)
    }

    private func isStuck(_ part: Part) -> Bool {
        condition.withLock { stuck.contains(part) }
    }

    func fullFlushes(of part: Part) -> Int {
        condition.withLock { flushes[part, default: 0] }
    }

    var failedFlushes: Int {
        condition.withLock { failed }
    }

    fileprivate func flush(_ part: Part) -> Int32? {
        let seconds = condition.withLock { () -> TimeInterval in
            flushes[part, default: 0] += 1
            let limit = Date(timeIntervalSinceNow: 60)
            while held.contains(part) {
                stuck.insert(part)
                guard condition.wait(until: limit) else { break }
            }
            stuck.remove(part)
            return waits[part, default: 0]
        }
        if seconds > 0 { Thread.sleep(forTimeInterval: seconds) }
        return condition.withLock {
            guard let code = failures[part] else { return nil }
            failed += 1
            return code
        }
    }
}

private enum SlowDriveHooks {
    private struct OpenFile {
        let drive: SlowDrive
        let part: SlowDrive.Part
    }

    private typealias File = UnsafeMutablePointer<sqlite3_file>
    private typealias Methods = UnsafePointer<sqlite3_io_methods>

    private static let lock = NSLock()
    nonisolated(unsafe) private static var drives: [String: SlowDrive] = [:]
    nonisolated(unsafe) private static var files: [File: OpenFile] = [:]
    nonisolated(unsafe) private static var originals: [File: Methods] = [:]
    nonisolated(unsafe) private static var copies: [Methods: Methods] = [:]
    nonisolated(unsafe) private static var usual: UnsafeMutablePointer<sqlite3_vfs>?

    static let installed: Bool = {
        guard Database.sqlCipherStartStatus == SQLITE_OK, let found = sqlite3_vfs_find(nil) else {
            return false
        }
        usual = found
        let copy = UnsafeMutablePointer<sqlite3_vfs>.allocate(capacity: 1)
        copy.initialize(to: found.pointee)
        copy.pointee.pNext = nil
        copy.pointee.zName = UnsafePointer(strdup("recall-slow-drive"))
        copy.pointee.xOpen = { system, name, file, flags, outFlags in
            SlowDriveHooks.open(system, name, file, flags, outFlags)
        }
        return sqlite3_vfs_register(copy, 1) == SQLITE_OK
    }()

    static func add(_ drive: SlowDrive, folder: String) {
        lock.withLock { drives[folder] = drive }
    }

    static func remove(folder: String) {
        lock.withLock { _ = drives.removeValue(forKey: folder) }
    }

    private static func open(
        _ system: UnsafeMutablePointer<sqlite3_vfs>?,
        _ name: UnsafePointer<CChar>?,
        _ file: File?,
        _ flags: Int32,
        _ outFlags: UnsafeMutablePointer<Int32>?
    ) -> Int32 {
        guard let original = usual?.pointee.xOpen else { return SQLITE_CANTOPEN }
        let status = original(system, name, file, flags, outFlags)
        guard status == SQLITE_OK, let file else { return status }
        lock.withLock {
            files[file] = nil
            originals[file] = nil
            guard let name, let methods = file.pointee.pMethods else { return }
            let path = String(cString: name)
            let part: SlowDrive.Part
            if flags & SQLITE_OPEN_MAIN_DB != 0 {
                part = .database
            } else if flags & SQLITE_OPEN_WAL != 0 {
                part = .journal
            } else {
                return
            }
            guard let drive = drives.first(where: { path.contains($0.key) })?.value else { return }
            files[file] = OpenFile(drive: drive, part: part)
            originals[file] = methods
            file.pointee.pMethods = copy(of: methods)
        }
        return status
    }

    private static func copy(of methods: Methods) -> Methods {
        if let known = copies[methods] { return known }
        let copy = UnsafeMutablePointer<sqlite3_io_methods>.allocate(capacity: 1)
        copy.initialize(to: methods.pointee)
        copy.pointee.xSync = { file, flags in SlowDriveHooks.sync(file, flags) }
        copies[methods] = UnsafePointer(copy)
        return UnsafePointer(copy)
    }

    private static func sync(_ file: File?, _ flags: Int32) -> Int32 {
        guard let file else { return SQLITE_IOERR }
        let (open, methods) = lock.withLock { (files[file], originals[file]) }
        guard let original = methods?.pointee.xSync else { return SQLITE_IOERR }
        if let open, flags & 0x0f == SQLITE_SYNC_FULL, let code = open.drive.flush(open.part) {
            return code
        }
        return original(file, flags)
    }
}
