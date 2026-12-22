import Foundation
import Network
import RecallCore
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

enum Probe {
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return Double(info.phys_footprint) / 1_048_576
    }
    static func fds() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1 }
    static func threads() -> Int {
        var list: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS else { return -1 }
        if let list {
            for i in 0..<Int(count) { mach_port_deallocate(mach_task_self_, list[i]) }
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), vm_size_t(Int(count) * MemoryLayout<thread_t>.stride))
        }
        return Int(count)
    }
    static func line(_ label: String) {
        print("STRESS \(label): \(String(format: "%.1f", footprintMB())) MB, \(fds()) fds, \(threads()) threads")
        fflush(stdout)
    }
    static func heap(_ pattern: String) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/heap")
        p.arguments = ["-q", "\(getpid())"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "heap failed" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        return lines.filter { pattern.isEmpty || $0.contains(pattern) }.joined(separator: "\n")
    }
}

func openSocket(_ port: UInt16) -> Int32 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
    var target = sockaddr_in()
    target.sin_family = sa_family_t(AF_INET)
    target.sin_port = port.bigEndian
    inet_pton(AF_INET, "127.0.0.1", &target.sin_addr)
    let ok = withUnsafePointer(to: &target) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    if ok != 0 { close(fd); return -1 }
    return fd
}

func write(_ fd: Int32, _ data: Data) { _ = data.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) } }

@Suite(.serialized) struct ZZServerLoad {
    @Test func d_manyClientsWhileRecording() async throws {
        let test = try await TestServer.start()
        for i in 0..<5_000 {
            try test.database.moments.insert(Moment(timestamp: test.now.addingTimeInterval(-Double(i) * 10), appName: "App\(i % 20)", bundleID: "com.example.app\(i % 20)", windowTitle: "Window \(i % 300)", text: "budget line \(i) with several words about project \(i % 77) and review notes", source: .accessibility))
        }
        Probe.line("clients start")
        let started = Date()
        let stop = Date().addingTimeInterval(ServerNight.seconds ?? 30)
        final class Tally: @unchecked Sendable {
            let lock = NSLock(); var ok = 0; var bad: [String: Int] = [:]; var slowest = 0.0; var writes = 0; var writeErrors = 0; var slowWrite = 0.0
        }
        let tally = Tally()
        let calls = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","clientInfo":{"name":"x"}}}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"search","arguments":{"q":"budget"}}}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_current_context","arguments":{}}}"#,
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"get_recent_activity","arguments":{}}}"#,
            #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"ask","arguments":{"q":"what did I do about the budget today?"}}}"#,
            #"{"jsonrpc":"2.0","id":6,"method":"tools/list"}"#,
        ]
        await withTaskGroup(of: Void.self) { group in
            for client in 0..<24 {
                group.addTask {
                    var turn = client
                    while Date() < stop {
                        turn += 1
                        let body = calls[turn % calls.count]
                        let request = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(test.port)\r\nAuthorization: Bearer \(test.token)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
                        if turn % 5 == 0 {
                            let fd = openSocket(test.port)
                            if fd >= 0 { write(fd, Data(request.utf8)); usleep(useconds_t((UInt64(turn) &* 7_919 &+ ServerNight.seed) % 20_000)); close(fd) }
                            continue
                        }
                        let began = Date()
                        let reply = (try? await RawHTTP.send(request, port: test.port)) ?? "connect failed"
                        let took = Date().timeIntervalSince(began)
                        let good = reply.hasPrefix("HTTP/1.1 200") && !reply.contains("\"isError\":true")
                        if took > 2.5 || !good {
                            print("SLOWAT \(Int(began.timeIntervalSince(started))) kind \(turn % calls.count) took \(String(format: "%.1f", took)) \(good ? "answered" : reply.isEmpty ? "EMPTY" : "BAD")")
                        }
                        tally.lock.withLock {
                            tally.slowest = max(tally.slowest, took)
                            if good { tally.ok += 1 } else { tally.bad[String(reply.prefix(60)) + "|" + String(body.prefix(110).suffix(50)) + (reply.isEmpty ? "EMPTY" : String(reply.suffix(120))), default: 0] += 1 }
                        }
                    }
                }
            }
            group.addTask {
                var i = 0
                while Date() < stop {
                    i += 1
                    let began = Date()
                    do {
                        try test.database.moments.insert(Moment(timestamp: Date(), appName: "Live", bundleID: "com.example.live", windowTitle: "Live \(i)", text: "live text \(i) budget", source: .accessibility))
                        tally.lock.withLock { tally.writes += 1 }
                    } catch { tally.lock.withLock { tally.writeErrors += 1 } }
                    let took = Date().timeIntervalSince(began)
                    tally.lock.withLock { tally.slowWrite = max(tally.slowWrite, took) }
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
            group.addTask {
                while Date() < stop {
                    try? await Task.sleep(for: .seconds(10))
                    Probe.line("clients ok \(tally.lock.withLock { tally.ok })")
                }
            }
        }
        print("STRESS clients ok \(tally.ok) slowest \(tally.slowest)s writes \(tally.writes) writeErrors \(tally.writeErrors) slowestWrite \(tally.slowWrite)s")
        for (k, v) in tally.bad { print("STRESS bad \(v)x \(k)") }
        try await Task.sleep(for: .seconds(3))
        Probe.line("clients end, busy \(test.server.hasActiveRequests)")
        print("NIGHT APPS answers \(tally.ok) wrong \(tally.bad.values.reduce(0, +)) slowest \(tally.slowest) writes \(tally.writes) write errors \(tally.writeErrors) memory \(Int(Probe.footprintMB())) MB handles \(Probe.fds())")
        print("Test run with 1 tests: SERVER LOAD ok \(tally.ok) slowest \(tally.slowest) writes \(tally.writes) write errors \(tally.writeErrors) slowest write \(tally.slowWrite) bad \(tally.bad.values.reduce(0, +)) passed")
        for (k, v) in tally.bad { print("error: SERVER LOAD bad \(v)x \(k)") }
        #expect(tally.ok > 300 && tally.bad.isEmpty && tally.writes > 100 && tally.writeErrors == 0)
        #expect(!test.server.hasActiveRequests)
        test.stop()
    }
}
