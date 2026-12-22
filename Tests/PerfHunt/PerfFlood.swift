import Darwin
import Foundation

struct FloodCall: Codable {
    var method: String
    var target: String
    var body: Data
}

struct Flood {
    var calls: [ServeCall]
    var token: String
    var status: String

    static func threads() -> Int {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        guard proc_pidinfo(getpid(), PROC_PIDTASKINFO, 0, &info, size) == size else { return 0 }
        return Int(info.pti_threadnum)
    }

    func run(port: UInt16, clients: Int, seconds: Double, in folder: URL) throws -> String {
        let file = folder.appendingPathComponent("flood.json")
        let list = calls.map { FloodCall(method: $0.method, target: $0.target, body: $0.body) }
        try JSONEncoder().encode(list).write(to: file)
        let child = Process()
        child.executableURL = Bundle.main.executableURL
        child.arguments = [
            "floodclient", folder.path, file.path, "\(port)", token, "\(clients)", "\(seconds)",
            status,
        ]
        let output = Pipe()
        child.standardOutput = output
        try child.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func client(_ arguments: [String]) throws {
        let calls = try JSONDecoder().decode(
            [FloodCall].self, from: Data(contentsOf: URL(fileURLWithPath: arguments[3]))
        )
        let port = UInt16(arguments[4])!
        let token = arguments[5]
        let clients = Int(arguments[6])!
        let seconds = Double(arguments[7])!
        let status = arguments[8]
        let lock = NSLock()
        var waits: [Double] = []
        var refused = 0
        var unanswered = 0
        var wrong = 0
        let group = DispatchGroup()
        let begun = ContinuousClock.now
        for client in 0..<clients {
            group.enter()
            let thread = Thread {
                var turn = client
                repeat {
                    let call = calls[turn % calls.count]
                    let start = ContinuousClock.now
                    let reply = ask(call, port: port, token: token)
                    let took = (ContinuousClock.now - start) / .seconds(1)
                    lock.withLock {
                        switch reply {
                        case nil: refused += 1
                        case "": unanswered += 1
                        case let line? where line.contains(" \(status) "): waits.append(took)
                        default: wrong += 1
                        }
                    }
                    if reply == nil { usleep(50_000) }
                    turn += 1
                } while ContinuousClock.now - begun < .seconds(seconds)
                group.leave()
            }
            thread.stackSize = 262_144
            thread.start()
        }
        group.wait()
        waits.sort()
        print(
            String(
                format:
                    "%d right, middle %.2f, slowest %.2f, not connected %d, no answer %d, other answer %d",
                waits.count, waits.isEmpty ? 0 : waits[waits.count / 2], waits.last ?? 0, refused,
                unanswered, wrong
            )
        )
    }

    private static func ask(_ call: FloodCall, port: UInt16, token: String) -> String? {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var on: Int32 = 1
        setsockopt(
            descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)
        )
        var limit = timeval(tv_sec: 60, tv_usec: 0)
        setsockopt(
            descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size)
        )
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return nil }
        var request = Data(
            """
            \(call.method) \(call.target) HTTP/1.1\r
            Host: 127.0.0.1:\(port)\r
            Authorization: Bearer \(token)\r
            Content-Type: application/json\r
            Content-Length: \(call.body.count)\r
            \r

            """.utf8
        )
        request.append(call.body)
        let whole = request.withUnsafeBytes { bytes -> Bool in
            var sent = 0
            while sent < bytes.count {
                let count = write(descriptor, bytes.baseAddress! + sent, bytes.count - sent)
                guard count > 0 else { return false }
                sent += count
            }
            return true
        }
        guard whole else { return "" }
        var first = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            guard count > 0 else { break }
            if first.count < 64 { first.append(contentsOf: buffer[0..<min(count, 64)]) }
        }
        return String(decoding: first, as: UTF8.self).components(separatedBy: "\r\n")[0]
    }
}

final class FloodThreads: @unchecked Sendable {
    private let lock = NSLock()
    private var most = Flood.threads()
    private var stopped = false
    let before = Flood.threads()

    init() {
        Thread.detachNewThread { [self] in
            while !lock.withLock({ stopped }) {
                let now = Flood.threads()
                lock.withLock { most = max(most, now) }
                usleep(5_000)
            }
        }
    }

    func finish() -> Int {
        lock.withLock {
            stopped = true
            return most
        }
    }
}
