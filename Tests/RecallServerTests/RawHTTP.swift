import Foundation

/// Sends hand-written request bytes over a plain socket and returns the
/// response text. URLSession always sets its own Host header, so the Host
/// and Origin tests need this to send what an attacker's browser would.
enum RawHTTP {
    struct ConnectFailed: Error {
        var code: Int32
    }

    /// Runs on a GCD thread, not in the test's task. A blocking `recv` on
    /// one of the few threads Swift concurrency shares between all tests
    /// can starve the server under test on a small CI runner.
    static func send(_ request: String, to address: String = "127.0.0.1", port: UInt16)
        async throws -> String
    {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(
                    with: Result { try sendBlocking(request, to: address, port: port) }
                )
            }
        }
    }

    private static func sendBlocking(_ request: String, to address: String, port: UInt16) throws
        -> String
    {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        defer { close(socket) }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var target = sockaddr_in()
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = port.bigEndian
        inet_pton(AF_INET, address, &target.sin_addr)
        let connected = withUnsafePointer(to: &target) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { throw ConnectFailed(code: errno) }

        let bytes = Array(request.utf8)
        _ = bytes.withUnsafeBytes { Darwin.send(socket, $0.baseAddress, bytes.count, 0) }
        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = recv(socket, &buffer, buffer.count, 0)
            guard count > 0 else { break }
            response.append(contentsOf: buffer[0..<count])
        }
        return String(decoding: response, as: UTF8.self)
    }

    /// The first IPv4 address of this Mac that is not loopback, such as its
    /// Wi-Fi address. Nil when the Mac has none.
    static func lanAddress() -> String? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return nil }
        defer { freeifaddrs(first) }
        var current = first
        while let entry = current {
            defer { current = entry.pointee.ifa_next }
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == AF_INET
            else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(
                address,
                socklen_t(address.pointee.sa_len),
                &host,
                socklen_t(host.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            let text = String(decoding: host.prefix { $0 != 0 }.map(UInt8.init), as: UTF8.self)
            if !text.hasPrefix("127.") {
                return text
            }
        }
        return nil
    }
}
