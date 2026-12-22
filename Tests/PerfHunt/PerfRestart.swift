import Foundation
import RecallCore
import RecallKit

@testable import RecallServer
@testable import RecallStorage

final class RestartFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = true

    var isOn: Bool { lock.withLock { on } }
    func stop() { lock.withLock { on = false } }
}

enum Restart {
    static func line(_ name: String, _ values: [Double]) {
        let sorted = values.sorted()
        print(
            String(
                format: "RESTART\t%@\t%d times\tmiddle %.0f ms\tslowest %.0f ms\tover 5 s %d",
                name as NSString, sorted.count, sorted[sorted.count / 2], sorted[sorted.count - 1],
                sorted.filter { $0 > 5_000 }.count
            )
        )
    }

    static func since(_ start: ContinuousClock.Instant) -> Double {
        (ContinuousClock.now - start) / .milliseconds(1)
    }

    static func quiet(_ server: HTTPServer, from start: ContinuousClock.Instant) -> Double {
        var window = UpdateClientWindow()
        while !window.ready(busy: server.hasActiveRequests, at: .now) {
            guard since(start) < 15_000 else { return 15_000 }
            usleep(20_000)
        }
        return since(start)
    }

    static func ask(_ calls: [ServeCall], apps: Int, _ socket: ServeSocket, _ group: DispatchGroup) {
        for app in 0..<apps {
            group.enter()
            Thread.detachNewThread {
                _ = socket.answer(calls[app % calls.count])
                group.leave()
            }
        }
    }

    static func cycle(
        _ serve: Serve,
        _ name: String,
        times: Int,
        apps: [ServeCall] = [],
        count: Int = 0
    ) async throws {
        let search = serve.tool("search, medium word", "search", ["q": Ops.medium])
        let port = serve.socket.port
        var server = HTTPServer(
            queries: serve.queries, dataDirectory: serve.folder, claudeHidden: ShareFilter()
        )
        _ = try await server.start(port: port)
        _ = serve.socket.answer(search)
        var stops: [Double] = []
        var starts: [Double] = []
        var firsts: [Double] = []
        var seconds: [Double] = []
        for _ in 0..<times {
            var start = ContinuousClock.now
            server.stop()
            stops.append(since(start))
            server = HTTPServer(
                queries: serve.queries, dataDirectory: serve.folder, claudeHidden: ShareFilter()
            )
            start = .now
            while true {
                do {
                    _ = try await server.start(port: port)
                    break
                } catch {
                    guard since(start) < 20_000 else { throw error }
                    usleep(10_000)
                }
            }
            starts.append(since(start))
            let group = DispatchGroup()
            if count > 0 {
                ask(apps, apps: count, serve.socket, group)
                usleep(20_000)
            }
            start = .now
            guard !serve.socket.answer(search).isEmpty else { fatalError("no answer") }
            firsts.append(since(start))
            group.wait()
            start = .now
            _ = serve.socket.answer(search)
            seconds.append(since(start))
        }
        server.stop()
        line(name + ": stop", stops)
        line(name + ": listen again", starts)
        line(name + ": first search", firsts)
        line(name + ": next search", seconds)
    }

    static func run(_ folder: URL) async throws {
        let whole = ContinuousClock.now
        let serve = try await Serve(folder)
        let opened = since(whole)
        let all = serve.calls()
        func call(_ name: String) -> ServeCall { all.first { $0.name == name }! }
        let ordinary = [
            call("MCP search, medium word"), call("MCP ask, short"),
            call("MCP search, common word, 100"), call("MCP context"),
        ]
        let start = ContinuousClock.now
        _ = serve.socket.answer(call("MCP search, medium word"))
        print(
            String(
                format: "RESTART\tnew process: open %.0f ms, very first search %.0f ms", opened,
                since(start)
            )
        )
        for apps in [1, 8, 24] {
            var waits: [Double] = []
            for _ in 0..<3 {
                let group = DispatchGroup()
                let start = ContinuousClock.now
                ask(ordinary, apps: apps, serve.socket, group)
                usleep(50_000)
                waits.append(quiet(serve.server, from: start))
                group.wait()
            }
            line("update waits for \(apps) apps asking once", waits)
        }
        for apps in [4, 8] {
            let asking = RestartFlag()
            let group = DispatchGroup()
            for app in 0..<apps {
                group.enter()
                Thread.detachNewThread {
                    usleep(UInt32(app) * 300_000)
                    var next = app
                    while asking.isOn {
                        _ = serve.socket.answer(ordinary[next % ordinary.count])
                        next += 1
                        for _ in 0..<30 where asking.isOn { usleep(100_000) }
                    }
                    group.leave()
                }
            }
            usleep(3_000_000)
            var waits: [Double] = []
            for _ in 0..<4 {
                waits.append(quiet(serve.server, from: .now))
                usleep(700_000)
            }
            asking.stop()
            group.wait()
            line("update waits for \(apps) apps asking every 3 s", waits)
        }
        serve.server.stop()

        try await cycle(serve, "quiet", times: 15)
        try await cycle(serve, "24 apps come back at once", times: 3, apps: ordinary, count: 24)
        let burning = RestartFlag()
        for _ in 0..<(ProcessInfo.processInfo.activeProcessorCount * 2) {
            Thread.detachNewThread {
                var value = 1.0
                while burning.isOn {
                    for step in 1...200_000 { value = (value + Double(step)).squareRoot() }
                }
                if value < 0 { print(value) }
            }
        }
        try await cycle(serve, "every core busy", times: 15)
        try await cycle(serve, "every core busy, 24 apps", times: 2, apps: ordinary, count: 24)
        burning.stop()
        let working = RestartFlag()
        for _ in 0..<(ProcessInfo.processInfo.activeProcessorCount * 2) {
            Task.detached(priority: .medium) {
                var value = 1.0
                while working.isOn {
                    let end = ContinuousClock.now + .milliseconds(100)
                    while ContinuousClock.now < end { value = (value + 1).squareRoot() }
                    await Task.yield()
                }
                if value < 0 { print(value) }
            }
        }
        try await cycle(serve, "Recall's shared threads busy", times: 15)
        try await cycle(
            serve, "Recall's shared threads busy, 24 apps", times: 2, apps: ordinary, count: 24
        )
        working.stop()
    }
}
