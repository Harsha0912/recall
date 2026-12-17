import Darwin
import Foundation

struct BackupRetirement: Codable {
    private struct Identity: Codable, Equatable {
        let device: Int32
        let inode: UInt64
        let created: Int
        let fraction: Int
        let bytes: Int64
        let modified: Int
        let nanoseconds: Int

        static func read(_ name: String, at directory: Int32) throws -> Self? {
            var info = stat()
            guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno == ENOENT { return nil }
                throw Failure.incomplete
            }
            guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                info.st_uid == geteuid()
            else { throw Failure.incomplete }
            return Self(
                device: info.st_dev,
                inode: info.st_ino,
                created: info.st_birthtimespec.tv_sec,
                fraction: info.st_birthtimespec.tv_nsec,
                bytes: info.st_size,
                modified: info.st_mtimespec.tv_sec,
                nanoseconds: info.st_mtimespec.tv_nsec
            )
        }
    }

    private enum Part: String, Codable, CaseIterable {
        case database = ""
        case journal = "-wal"
        case cache = "-shm"
    }

    private struct File: Codable {
        let date: Date
        let part: Part
        let identity: Identity
        let claim: UUID

        var base: String {
            RecallDatabase.fileName + DatabaseUpgrade.backupInfix + DatabaseUpgrade.stamp(date)
        }

        var name: String { base + part.rawValue }

        func remove(at directory: Int32) throws {
            let staged = ".retiring-" + claim.uuidString
            let original = try Identity.read(name, at: directory)
            let moved = try Identity.read(staged, at: directory)
            if original == nil && moved == nil { return }
            if let original {
                guard original == identity, moved == nil,
                    renameatx_np(directory, name, directory, staged, UInt32(RENAME_EXCL)) == 0
                else { throw Failure.incomplete }
            }
            guard try Identity.read(staged, at: directory) == identity,
                unlinkat(directory, staged, 0) == 0
            else { throw Failure.incomplete }
        }
    }

    enum Failure: Error, CustomStringConvertible {
        case unreadable
        case incomplete

        var description: String {
            switch self {
            case .unreadable:
                "Could not check for database copies from before an upgrade"
            case .incomplete:
                "Could not safely finish removing a database copy from before an upgrade"
            }
        }
    }

    private var files: [File] = []
    private var unreadable = false
    private var isEmpty: Bool { !unreadable && files.isEmpty }

    private static func folder(_ directory: URL) throws -> Int32 {
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.incomplete }
        return fd
    }

    static func pending(in database: Database) throws -> Self? {
        guard try Schema.hasTable("backup_retirement", in: database) else { return nil }
        let row = try database.prepare("SELECT plan FROM backup_retirement WHERE id = 1")
        guard try row.step() else { return nil }
        return try JSONDecoder().decode(Self.self, from: row.data(at: 0))
    }

    private mutating func inventory(in directory: URL) throws {
        let fd = try Self.folder(directory)
        defer { close(fd) }
        let backups = try DatabaseUpgrade.listBackups(in: directory, includingSidecars: true)
        let known = Set(files.map(\.name))
        unreadable = false
        for item in backups {
            let canonical =
                RecallDatabase.fileName + DatabaseUpgrade.backupInfix
                + DatabaseUpgrade.stamp(item.date)
            guard canonical == item.name else {
                unreadable = true
                continue
            }
            for part in Part.allCases {
                let name = item.name + part.rawValue
                if known.contains(name) { continue }
                do {
                    guard let identity = try Identity.read(name, at: fd) else { continue }
                    files.append(
                        File(date: item.date, part: part, identity: identity, claim: UUID())
                    )
                } catch {
                    unreadable = true
                }
            }
        }
    }

    static func enqueue(in database: Database, directory: URL) throws {
        let previous = try pending(in: database)
        var plan = previous ?? Self()
        do {
            try plan.inventory(in: directory)
        } catch {
            plan.unreadable = true
        }
        if previous != nil || !plan.isEmpty { try plan.save(in: database) }
    }

    private func save(in database: Database) throws {
        if isEmpty {
            try database.execute("DELETE FROM backup_retirement")
            return
        }
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS backup_retirement (
                id INTEGER PRIMARY KEY CHECK (id = 1), plan BLOB NOT NULL
            )
            """
        )
        let insert = try database.prepare(
            "INSERT OR REPLACE INTO backup_retirement (id, plan) VALUES (1, ?)"
        )
        try insert.bind(JSONEncoder().encode(self), at: 1)
        _ = try insert.step()
    }

    struct Result {
        var removed: [String] = []
        var errors: [String] = []
    }

    private mutating func removeFiles(in directory: URL) throws -> Result {
        if files.isEmpty && unreadable { return Result(errors: [Failure.unreadable.description]) }
        let fd = try Self.folder(directory)
        defer { close(fd) }
        let groups = Set(files.map(\.base))
        files = files.filter { file in
            do {
                try file.remove(at: fd)
                return false
            } catch {
                return true
            }
        }
        guard fsync(fd) == 0 else { throw Failure.incomplete }
        let remaining = Set(files.map(\.base))
        let removed = groups.subtracting(remaining).filter { base in
            guard unreadable else { return true }
            do {
                return try Part.allCases.allSatisfy { part in
                    try Identity.read(base + part.rawValue, at: fd) == nil
                }
            } catch {
                return false
            }
        }
        var result = Result(removed: removed.sorted())
        if unreadable { result.errors.append(Failure.unreadable.description) }
        if !remaining.isEmpty { result.errors.append(Failure.incomplete.description) }
        return result
    }

    static func finish(in database: Database, directory: URL) throws -> Result {
        guard try database.locked({ try pending(in: database) != nil }) else { return Result() }
        return try database.inTransaction {
            guard var job = try pending(in: database) else { return Result() }
            let result = try job.removeFiles(in: directory)
            try job.save(in: database)
            return result
        }
    }
}

extension RecallDatabase {
    public func hasPendingBackupRemoval() throws -> Bool {
        try database.locked { try BackupRetirement.pending(in: database) != nil }
    }
}
