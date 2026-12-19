import Darwin
import Foundation
import os

package enum PeerRelayEnd: Equatable, Sendable {
    case clientClosed, recallClosed
    case refused(PeerFailure)
}

package final class PeerRelayCancel: Sendable {
    private struct State {
        var fd: Int32?
        var cancelled = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    package init() {}

    package var isCancelled: Bool {
        state.withLock { $0.cancelled }
    }

    package func cancel() {
        state.withLock { state in
            guard !state.cancelled else { return }
            state.cancelled = true
            if let fd = state.fd { shutdown(fd, SHUT_RDWR) }
        }
    }

    package func cancel(after grace: TimeInterval, queue: DispatchQueue = .global(qos: .utility)) {
        queue.asyncAfter(deadline: .now() + max(grace, 0)) { [self] in cancel() }
    }

    func attach(_ fd: Int32) -> Bool {
        state.withLock { state in
            guard !state.cancelled else { return false }
            state.fd = fd
            return true
        }
    }

    func detach() {
        state.withLock { $0.fd = nil }
    }
}

package enum PeerRelay {
    package static func run(
        dataDirectory: URL,
        registration: UUID?,
        policy: PeerPolicy,
        input: Int32 = STDIN_FILENO,
        output: Int32 = STDOUT_FILENO,
        cancel: PeerRelayCancel? = nil
    ) -> PeerRelayEnd {
        let fd: Int32
        do {
            fd = try connect(dataDirectory: dataDirectory, policy: policy)
        } catch {
            return .refused(error as? PeerFailure ?? .unavailable)
        }
        PeerSocket.timeout(fd, SO_RCVTIMEO, seconds: 10)
        let lines = PeerLines(fd: fd, limit: 64)
        guard PeerSocket.send(fd, PeerSocket.hello(registration: registration)),
            let welcome = lines.next(), PeerSocket.isWelcome(welcome)
        else {
            close(fd)
            return .refused(.refused)
        }
        PeerSocket.timeout(fd, SO_RCVTIMEO, seconds: 0)
        guard cancel?.attach(fd) ?? true else {
            close(fd)
            return .recallClosed
        }
        guard PeerSocket.send(output, lines.buffer) else {
            cancel?.detach()
            close(fd)
            return .clientClosed
        }
        let ending = OSAllocatedUnfairLock<PeerRelayEnd?>(initialState: nil)
        let first = DispatchSemaphore(value: 0)
        let toClient = DispatchGroup()
        let both = DispatchGroup()
        @Sendable func finish(_ end: PeerRelayEnd) {
            let won = ending.withLock { ending -> Bool in
                guard ending == nil else { return false }
                ending = end
                return true
            }
            if won { first.signal() }
        }
        for (source, destination, ended, failed, group) in [
            (fd, output, PeerRelayEnd.recallClosed, PeerRelayEnd.clientClosed, toClient),
            (input, fd, .clientClosed, .recallClosed, DispatchGroup()),
        ] {
            group.enter()
            both.enter()
            Thread.detachNewThread {
                finish(copy(from: source, to: destination) ? ended : failed)
                group.leave()
                both.leave()
            }
        }
        first.wait()
        cancel?.detach()
        shutdown(fd, SHUT_RDWR)
        _ = toClient.wait(timeout: .now() + 2)
        both.notify(queue: .global()) { close(fd) }
        return ending.withLock { $0 } ?? .recallClosed
    }

    static func connect(dataDirectory: URL, policy: PeerPolicy) throws -> Int32 {
        let folder = PeerSocket.folder(in: dataDirectory)
        let path = PeerSocket.path(in: dataDirectory).path
        guard PeerSocket.entry(at: folder.path) != nil else { throw PeerFailure.unavailable }
        try PeerSocket.requirePrivateFolder(folder)
        guard let entry = PeerSocket.entry(at: path) else { throw PeerFailure.unavailable }
        guard PeerSocket.isOwnSocket(entry) else { throw PeerFailure.unsafeFolder }
        let fd = try PeerSocket.stream()
        guard PeerSocket.connect(fd, to: path) else {
            close(fd)
            throw PeerFailure.unavailable
        }
        guard let token = PeerSocket.token(fd), policy.admit(token) != nil else {
            close(fd)
            throw PeerFailure.refused
        }
        return fd
    }

    private static func copy(from source: Int32, to destination: Int32) -> Bool {
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(source, &chunk, chunk.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return true }
            guard PeerSocket.send(destination, Data(chunk[0..<count])) else { return false }
        }
    }
}
