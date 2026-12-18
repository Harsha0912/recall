import Darwin
import Foundation

enum PeerSocket {
    static let lineLimit = 1 << 20

    static func folder(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent("relay", isDirectory: true)
    }

    static func path(in dataDirectory: URL) -> URL {
        folder(in: dataDirectory).appendingPathComponent("mcp.sock")
    }

    static func requirePrivateFolder(_ folder: URL) throws {
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
            info.st_uid == geteuid(), info.st_mode & 0o077 == 0
        else { throw PeerFailure.unsafeFolder }
    }

    static func entry(at path: String) -> stat? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return info
    }

    static func isOwnSocket(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFSOCK && info.st_uid == geteuid()
    }

    static let welcome = line(["recall-relay": 1])

    static func hello(registration: UUID?) -> Data {
        line(["recall-relay": 1, "registration": registration?.uuidString ?? ""])
    }

    static func isWelcome(_ line: Data) -> Bool {
        line + Data([0x0A]) == welcome
    }

    static func address(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw PeerFailure.pathTooLong
        }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }

    static func stream() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw PeerFailure.system(errno) }
        configure(fd)
        return fd
    }

    static func configure(_ fd: Int32) {
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var on: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        timeout(fd, SO_SNDTIMEO, seconds: 10)
    }

    static func timeout(_ fd: Int32, _ option: Int32, seconds: Int) {
        var value = timeval(tv_sec: seconds, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, option, &value, socklen_t(MemoryLayout<timeval>.size))
    }

    static func connect(_ fd: Int32, to path: String) -> Bool {
        guard var address = try? address(path) else { return false }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
    }

    static func bind(_ fd: Int32, to path: String) throws {
        var address = try address(path)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
        guard bound else { throw PeerFailure.system(errno) }
    }

    static func token(_ fd: Int32) -> audit_token_t? {
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0,
            size == MemoryLayout<audit_token_t>.size
        else { return nil }
        return token
    }

    static func send(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return true }
            var offset = 0
            while offset < buffer.count {
                let sent = Darwin.write(fd, base + offset, buffer.count - offset)
                if sent < 0 && errno == EINTR { continue }
                guard sent > 0 else { return false }
                offset += sent
            }
            return true
        }
    }

    static func release(
        _ fd: Int32,
        _ data: Data,
        within limit: Duration = .seconds(10)
    ) -> PeerRelease {
        let deadline = ContinuousClock.now + limit
        var lowest: Int32 = 0
        var size = socklen_t(MemoryLayout<Int32>.size)
        let chunk =
            getsockopt(fd, SOL_SOCKET, SO_SNDLOWAT, &lowest, &size) == 0 && lowest > 0
            ? Int(lowest) : 2_048
        return data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return .whole }
            var offset = 0
            var unsure = false
            while offset < buffer.count {
                let left = deadline - ContinuousClock.now
                guard left > .zero else { break }
                var watched = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let wait = Int32(min(10_000, (left / .milliseconds(1)).rounded(.up)))
                let ready = poll(&watched, 1, wait)
                if ready < 0 && errno == EINTR { continue }
                guard ready > 0 else {
                    if ready < 0 { break }
                    continue
                }
                let piece = min(chunk, buffer.count - offset)
                let sent = Darwin.send(fd, base + offset, piece, MSG_DONTWAIT)
                if sent > 0 {
                    offset += sent
                } else if !(sent < 0 && (errno == EINTR || errno == EAGAIN)) {
                    unsure = true
                    break
                }
            }
            if offset == buffer.count { return .whole }
            return offset > 0 || unsure ? .partial : .none
        }
    }

    static func line(_ object: [String: Any]) -> Data {
        var data =
            (try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys))
            ?? Data()
        data.append(0x0A)
        return data
    }
}

final class PeerLines {
    private let fd: Int32
    private let limit: Int
    private(set) var buffer = Data()

    init(fd: Int32, limit: Int = PeerSocket.lineLimit) {
        self.fd = fd
        self.limit = limit
    }

    func next() -> Data? {
        while true {
            if let end = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<end]
                buffer = Data(buffer[(end + 1)...])
                guard line.count <= limit else { return nil }
                return Data(line)
            }
            guard buffer.count <= limit else { return nil }
            var chunk = [UInt8](repeating: 0, count: 65_536)
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return nil }
            buffer.append(contentsOf: chunk[0..<count])
        }
    }
}

struct PeerHello {
    let registration: UUID?

    init?(_ line: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
            let text = object["registration"] as? String
        else { return nil }
        let registration = UUID(uuidString: text)
        guard PeerSocket.hello(registration: registration) == line + Data([0x0A]) else {
            return nil
        }
        self.registration = registration
    }
}
