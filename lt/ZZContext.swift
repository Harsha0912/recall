import Foundation
import RecallCore
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

private final class Notes: @unchecked Sendable {
    let lock = NSLock()
    var times: [String: [Double]] = [:]
    var empty: [String: Int] = [:]
    var other: [String: Int] = [:]
    var writes = 0
    func add(_ name: String, _ seconds: Double, _ reply: String) {
        lock.withLock {
            times[name, default: []].append(seconds)
            if reply.isEmpty { empty[name, default: 0] += 1 } else if !reply.hasPrefix("HTTP/1.1 200") || reply.contains("\"isError\":true") { other[name, default: 0] += 1 }
        }
    }
    func take() -> (times: [String: [Double]], empty: [String: Int], other: [String: Int], writes: Int) {
        lock.withLock {
            defer { times = [:]; empty = [:]; other = [:]; writes = 0 }
            return (times, empty, other, writes)
        }
    }
}

private func leave(_ request: String, port: UInt16, after microseconds: useconds_t) {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(fd) }
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
    var target = sockaddr_in()
    target.sin_family = sa_family_t(AF_INET)
    target.sin_port = port.bigEndian
    inet_pton(AF_INET, "127.0.0.1", &target.sin_addr)
    let connected = withUnsafePointer(to: &target) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    guard connected == 0 else { return }
    let data = Array(request.utf8)
    _ = send(fd, data, data.count, 0)
    usleep(microseconds)
}

@Suite(.serialized) struct ZZContext {
    @Test func contextAnswersWhileManyAppsAsk() async throws {
        let environment = ProcessInfo.processInfo.environment
        let length = Double(environment["RECALL_STRESS_SECONDS"] ?? "") ?? 20
        let gap = Int(environment["RECALL_WRITE_GAP_MS"] ?? "") ?? 20
        let test = try await TestServer.start()
        for i in 0..<5_000 {
            try test.database.moments.insert(Moment(timestamp: test.now.addingTimeInterval(-Double(i) * 10), appName: "App\(i % 20)", bundleID: "com.example.app\(i % 20)", windowTitle: "Window \(i % 300)", text: "budget line \(i) with several words about project \(i % 77) and review notes", source: .accessibility))
        }
        let calls = [
            ("initialize", #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","clientInfo":{"name":"x"}}}"#),
            ("search", #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"search","arguments":{"q":"budget"}}}"#),
            ("context", #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_current_context","arguments":{}}}"#),
            ("activity", #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"get_recent_activity","arguments":{}}}"#),
            ("ask", #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"ask","arguments":{"q":"what did I do about the budget today?"}}}"#),
            ("list", #"{"jsonrpc":"2.0","id":6,"method":"tools/list"}"#),
        ]
        func request(_ body: String) -> String {
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(test.port)\r\nAuthorization: Bearer \(test.token)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        }
        let requests = calls.map { ($0.0, request($0.1)) }
        let port = test.port
        let database = test.database
        let notes = Notes()
        let stop = Date().addingTimeInterval(length)
        func line(_ label: String, _ part: (times: [String: [Double]], empty: [String: Int], other: [String: Int], writes: Int)) -> String {
            let all = calls.map(\.0).map { name -> String in
                let sorted = (part.times[name] ?? []).sorted()
                guard let last = sorted.last else { return "\(name) -" }
                return "\(name) n \(sorted.count) mid \(Int(sorted[sorted.count / 2] * 1_000)) max \(Int(last * 1_000)) empty \(part.empty[name] ?? 0) bad \(part.other[name] ?? 0)"
            }
            return "CONTEXT \(label) writes \(part.writes) | " + all.joined(separator: " | ")
        }
        await withTaskGroup(of: Void.self) { group in
            for client in 0..<24 {
                group.addTask {
                    var turn = client
                    while Date() < stop {
                        turn += 1
                        let (name, text) = requests[turn % requests.count]
                        if turn % 5 == 0 {
                            leave(text, port: port, after: useconds_t((turn &* 7_919) % 20_000))
                            continue
                        }
                        let began = Date()
                        let reply = (try? await RawHTTP.send(text, port: port)) ?? "connect failed"
                        notes.add(name, Date().timeIntervalSince(began), reply)
                    }
                }
            }
            group.addTask {
                var i = 0
                while Date() < stop {
                    i += 1
                    if (try? database.moments.insert(Moment(timestamp: Date(), appName: "Live", bundleID: "com.example.live", windowTitle: "Live \(i)", text: "live text \(i) budget", source: .accessibility))) != nil { notes.lock.withLock { notes.writes += 1 } }
                    try? await Task.sleep(for: .milliseconds(gap))
                }
            }
            group.addTask {
                var at = 0
                while Date() < stop {
                    try? await Task.sleep(for: .seconds(20))
                    at += 20
                    print(line("at \(at)", notes.take()))
                }
            }
        }
        try await Task.sleep(for: .seconds(8))
        _ = notes.take()
        for _ in 0..<3 {
            for index in [2, 3] {
                let began = Date()
                let reply = (try? await RawHTTP.send(requests[index].1, port: port)) ?? "connect failed"
                notes.add(requests[index].0, Date().timeIntervalSince(began), reply)
            }
        }
        print(line("alone afterwards", notes.take()))
        print("CONTEXT busy afterwards \(test.server.hasActiveRequests)")
        test.stop()
    }
}
