import Foundation

package final class MediaRemoval: @unchecked Sendable {
    static let fileName = "media-removal.lock"

    private var descriptor: Int32

    package init(in directory: URL, waitingAtMost seconds: TimeInterval = 2) {
        descriptor = Self.open(in: directory)
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while descriptor >= 0, flock(descriptor, LOCK_SH | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR,
                ProcessInfo.processInfo.systemUptime < deadline
            else {
                end()
                return
            }
            usleep(5_000)
        }
    }

    package func end() {
        guard descriptor >= 0 else { return }
        close(descriptor)
        descriptor = -1
    }

    deinit { end() }

    static func isRunning(in directory: URL) -> Bool {
        let descriptor = open(in: directory)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        return flock(descriptor, LOCK_EX | LOCK_NB) != 0 && errno == EWOULDBLOCK
    }

    private static func open(in directory: URL) -> Int32 {
        Darwin.open(
            directory.appendingPathComponent(fileName, isDirectory: false).path,
            O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC,
            0o600
        )
    }
}
