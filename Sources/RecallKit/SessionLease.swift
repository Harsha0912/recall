import Darwin
import Foundation

package final class SessionLease: @unchecked Sendable {
    package let record: SessionRecord
    private let url: URL
    private let data: URL
    private let host: SessionHost
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "recall.session-lease", qos: .utility)
    private var fd: Int32
    private var sources: [any DispatchSourceProtocol] = []
    private var watching = false
    private var reported = false

    init(record: SessionRecord, url: URL, fd: Int32, data: URL, host: SessionHost) {
        self.record = record
        self.url = url
        self.fd = fd
        self.data = data
        self.host = host
    }

    deinit {
        end()
    }

    package func onStop(
        every interval: TimeInterval = 5,
        now: @escaping @Sendable () -> Date = { Date() },
        _ body: @escaping @Sendable (SessionStop) -> Void
    ) {
        let look: @Sendable () -> Void = { [weak self] in self?.check(now: now(), body) }
        let folder = open(RecallSessions.folder(in: data).path, O_EVTONLY | O_CLOEXEC)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now() + interval,
            repeating: interval,
            leeway: .milliseconds(Int(interval * 200))
        )
        timer.setEventHandler(handler: look)
        var added: [any DispatchSourceProtocol] = [timer]
        if folder >= 0 {
            let changes = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: folder,
                eventMask: [.write, .link, .rename, .delete],
                queue: queue
            )
            changes.setEventHandler(handler: look)
            changes.setCancelHandler { close(folder) }
            added.append(changes)
        }
        let started = lock.withLock { () -> Bool in
            guard fd >= 0, !watching else { return false }
            watching = true
            sources = added
            return true
        }
        guard started else {
            added.forEach {
                $0.cancel()
                $0.resume()
            }
            return
        }
        added.forEach { $0.resume() }
        queue.async(execute: look)
    }

    package func end() {
        let ending = lock.withLock { () -> (Int32, [any DispatchSourceProtocol])? in
            guard fd >= 0 else { return nil }
            defer {
                fd = -1
                sources = []
            }
            return (fd, sources)
        }
        guard case let (descriptor, running)? = ending else { return }
        running.forEach { $0.cancel() }
        var opened = stat()
        var current = stat()
        if fstat(descriptor, &opened) == 0, lstat(url.path, &current) == 0,
            opened.st_dev == current.st_dev, opened.st_ino == current.st_ino
        {
            unlink(url.path)
        }
        close(descriptor)
    }

    private func check(now: Date, _ body: (SessionStop) -> Void) {
        let open = lock.withLock { fd >= 0 && !reported }
        guard open, let stop = RecallSessions.activeStop(in: data, host: host, now: now) else {
            return
        }
        let first = lock.withLock { () -> Bool in
            guard fd >= 0, !reported else { return false }
            reported = true
            sources.forEach { $0.cancel() }
            sources = []
            return true
        }
        if first { body(stop) }
    }
}
