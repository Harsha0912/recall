import Darwin
import Foundation
import os

public enum TestRunFolder {
    public static let url = make(in: FileManager.default.temporaryDirectory)
    public static let short = make(in: URL(fileURLWithPath: "/tmp", isDirectory: true))

    private static let prefix = "recall-test-run-"
    private static let made = OSAllocatedUnfairLock<[URL]>(initialState: [])
    private static let removesAtExit: Void = {
        atexit { TestRunFolder.removeAll() }
    }()

    private static func make(in parent: URL) -> URL {
        removeEnded(in: parent)
        let folder = parent.appendingPathComponent("\(prefix)\(getpid())", isDirectory: true)
        remove(folder)
        try? FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        made.withLock { $0.append(folder) }
        removesAtExit
        return folder
    }

    private static func removeAll() {
        made.withLock { $0 }.forEach(remove)
    }

    public static func removeEnded(
        in parent: URL,
        hasEnded: (pid_t) -> Bool = { kill($0, 0) != 0 && errno == ESRCH }
    ) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        for name in names where name.hasPrefix(prefix) {
            guard let pid = pid_t(name.dropFirst(prefix.count)), pid > 0, hasEnded(pid) else {
                continue
            }
            remove(parent.appendingPathComponent(name, isDirectory: true))
        }
    }

    public static func remove(_ folder: URL) {
        for _ in 0..<20 {
            var info = stat()
            guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                info.st_uid == geteuid()
            else { return }
            if (try? FileManager.default.removeItem(at: folder)) != nil { return }
            unlock(folder)
            usleep(20_000)
        }
    }

    private static func unlock(_ folder: URL) {
        lchflags(folder.path, 0)
        chmod(folder.path, 0o700)
        let items = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for item in items {
            let url = folder.appendingPathComponent(item)
            var info = stat()
            guard lstat(url.path, &info) == 0 else { continue }
            if info.st_mode & S_IFMT == S_IFDIR {
                unlock(url)
            } else {
                lchflags(url.path, 0)
            }
        }
    }
}
