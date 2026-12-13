import Darwin
import Foundation
import RecallStorage

package enum UpdateProbeFixture {
    package enum Failure: Error { case unsafePath }

    package static func timestamp(base: Int) -> Date {
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
        return Date(timeIntervalSince1970: Double(base) + elapsed)
    }

    package static func root(id: UUID) throws -> URL {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let count = confstr(Int32(_CS_DARWIN_USER_TEMP_DIR), &buffer, Int(PATH_MAX))
        guard count > 1, count <= buffer.count, let path = realpath(buffer, nil) else {
            throw Failure.unsafePath
        }
        defer { free(path) }
        return URL(fileURLWithPath: String(cString: path), isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
    }

    package static func open(in directory: URL, create: Bool = false) throws -> RecallDatabase {
        guard let id = UUID(uuidString: directory.lastPathComponent),
            try root(id: id).path == directory.path
        else { throw Failure.unsafePath }
        let history = directory.appendingPathComponent("history", isDirectory: true)
        for folder in [directory, history] {
            var info = stat()
            guard fstatat(AT_FDCWD, folder.path, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0,
                info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(),
                info.st_mode & 0o777 == 0o700
            else { throw Failure.unsafePath }
        }

        let names = try FileManager.default.contentsOfDirectory(atPath: history.path)
        guard create ? names.isEmpty : names.contains(RecallDatabase.fileName) else {
            throw Failure.unsafePath
        }
        for name in names {
            var info = stat()
            let path = history.appendingPathComponent(name, isDirectory: false).path
            guard fstatat(AT_FDCWD, path, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0,
                info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
                info.st_nlink == 1, info.st_mode & 0o077 == 0
            else { throw Failure.unsafePath }
        }
        let key = Data(id.uuidString.utf8.prefix(DatabaseKey.byteCount))
        let store = InMemoryKeyStore(key: key)
        if create { return try RecallDatabase.open(in: history, keyStore: store) }
        let file = history.appendingPathComponent(RecallDatabase.fileName, isDirectory: false)
        return try RecallDatabase(databaseURL: file, keyStore: store)
    }
}
