import Foundation
import Network
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallServer

private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

enum ServerNight {
    static let environment = ProcessInfo.processInfo.environment
    static let seed = UInt64(environment["RECALL_STRESS_SEED"] ?? "") ?? UInt64(Date().timeIntervalSince1970 * 1_000)
    static let seconds = Double(environment["RECALL_STRESS_SECONDS"] ?? "")
}

private func part(_ label: String, of value: Any) -> Any? {
    Mirror(reflecting: value).children.first { $0.label == label }?.value
}

private func breakIfOpen(_ server: LocalServer) {
    guard let http = part("server", of: server) as? HTTPServer,
        let locked = part("listener", of: http) as? LockedListener,
        let active = locked.current,
        let listener = part("listener", of: active.http) as? NWListener
    else { return }
    listener.stateUpdateHandler?(.failed(.posix(.ENETDOWN)))
}

private func opens(_ port: UInt16) -> Bool {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    return withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
        }
    }
}

private func storm(_ id: Int, likeTheApp: Bool, fixed: Int, until end: Date) async throws -> (rounds: Int, breaks: Int) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("recall-storm-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = LocalServer(
        context: CaptureContext(
            config: RecallConfig(dataDirectory: folder, server: ServerSettings(enabled: true, port: fixed)),
            hardware: .heavy,
            database: try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()),
            mediaFiles: LazyMediaFiles { throw CocoaError(.featureUnsupported) }
        ),
        control: RecordingControl(dataDirectory: folder),
        retryWait: { try await Task.sleep(for: .milliseconds($0)) }
    )
    let seed = ServerNight.seed &+ UInt64(id)
    var dice = Dice(state: seed)
    var on = false
    var rounds = 0
    var breaks = 0
    var ports: Set<UInt16> = []
    func portNow() async -> UInt16? {
        let line = await server.statusLine()
        guard line.hasPrefix("listening on ") else { return nil }
        return line.split(separator: ":").last.flatMap { UInt16($0) }
    }
    while Date() < end {
        for _ in 0..<Int.random(in: 1...6, using: &dice) {
            switch Int.random(in: 0..<5, using: &dice) {
            case 0 where likeTheApp && on:
                breakIfOpen(server)
            case 0:
                async let first: Void = server.start()
                if Bool.random(using: &dice) { breakIfOpen(server) }
                try await first
                on = true
            case 1:
                async let ending: Void = server.stop()
                breakIfOpen(server)
                await ending
                on = false
            default:
                breaks += 1
                breakIfOpen(server)
            }
            if let port = await portNow() { ports.insert(port) }
            if Bool.random(using: &dice) { try await Task.sleep(for: .microseconds(Int.random(in: 0...3_000, using: &dice))) }
        }
        var agreed = false
        var last = ""
        let limit = Date().addingTimeInterval(8)
        while !agreed, Date() < limit {
            last = await server.statusLine()
            if on, let port = await portNow() {
                ports.insert(port)
                agreed = opens(port)
            } else if !on {
                agreed = last == "stopped" || last.hasPrefix("off")
            }
            if !agreed { try await Task.sleep(for: .milliseconds(5)) }
        }
if !agreed {
            let locked = (part("server", of: server) as? HTTPServer).flatMap { part("listener", of: $0) as? LockedListener }
            let real = locked?.current?.port
            print("error: LIKE APP \(likeTheApp) seed \(seed) storm \(id) round \(rounds) wanted \(on) status \(last) real port \(String(describing: real)) real opens \(real.map(opens) ?? false) loss \(String(describing: locked?.lastLoss))")
        }
        #expect(agreed)
        rounds += 1
    }
    await server.stop()
    try await Task.sleep(for: .milliseconds(100))
    let after = await server.statusLine()
    #expect(after == "stopped", "storm \(id): \(after)")
    let http = try #require(part("server", of: server) as? HTTPServer)
    #expect(!http.isListening)
    return (rounds, breaks)
}

private func freePort() -> Int {
    while true {
        let port = Int.random(in: 20_000..<40_000)
        if canBind(UInt16(port)) { return port }
    }
}

private func canBind(_ port: UInt16) -> Bool {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_port = port.bigEndian
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    return withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
        }
    }
}

@Suite(.serialized) struct ZZServerTimings {
    @Test(arguments: [true, false])
    func statusMatchesThePortAfterRandomFailuresAndStops(likeTheApp: Bool) async throws {
        let end = Date().addingTimeInterval(ServerNight.seconds ?? 30)
        let totals = try await withThrowingTaskGroup(of: (rounds: Int, breaks: Int).self) { group in
            for id in 0..<4 {
                let port = likeTheApp ? freePort() : 0
                group.addTask { try await storm(id, likeTheApp: likeTheApp, fixed: port, until: end) }
            }
            return try await group.reduce(into: (rounds: 0, breaks: 0)) {
                $0.rounds += $1.rounds
                $0.breaks += $1.breaks
            }
        }
        print("NIGHT SERVER like the app \(likeTheApp) rounds \(totals.rounds) breaks \(totals.breaks)")
        print("Test run with 1 tests: SERVER TIMINGS like the app \(likeTheApp) rounds \(totals.rounds) breaks \(totals.breaks) passed")
        #expect(totals.rounds > 100 && totals.breaks > 100, "too little: \(totals)")
    }
}
