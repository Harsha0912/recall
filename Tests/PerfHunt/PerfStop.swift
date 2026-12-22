import Foundation
import RecallCore

@testable import RecallKit
@testable import RecallServer
@testable import RecallStorage

enum Stop {
    static func insert(_ serve: Serve, _ number: Int) {
        try? serve.database.moments.insert(
            Moment(
                timestamp: Date(),
                appName: "Hold",
                bundleID: "test.Hold",
                windowTitle: "hold \(number)",
                text: "hold \(number)",
                source: .accessibility
            )
        )
    }

    static func run(_ folder: URL) async throws {
        let serve = try await Serve(folder)
        let all = serve.calls()
        let errors = all.filter { $0.name == "MCP errors, everything" }
        let names = ["MCP search, medium word", "MCP ask, short", "MCP search, common word, 100"]
        let ordinary = all.filter { names.contains($0.name) }
        for (name, calls) in [("quiet", []), ("errors x8", errors), ("ordinary x8", ordinary)] {
            let stopped = LossFlag()
            let group = DispatchGroup()
            if !calls.isEmpty {
                for client in 0..<8 {
                    group.enter()
                    Thread.detachNewThread {
                        var turn = client
                        while !stopped.isSet {
                            _ = serve.socket.answer(calls[turn % calls.count])
                            turn += 1
                        }
                        group.leave()
                    }
                }
            }
            try await Task.sleep(for: .seconds(2))
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                Thread.detachNewThread {
                    measure(name, serve)
                    done.resume()
                }
            }
            stopped.set()
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                group.notify(queue: .global()) { done.resume() }
            }
            print("STOPMB\t\(name)\t\(Int(ServeGauge.footprint()))")
        }
        serve.server.stop()
    }

    static func measure(_ name: String, _ serve: Serve) {
        let control = RecordingControl(dataDirectory: serve.folder)
        let deleter = RecentDeleter(
            database: serve.database,
            mediaFolder: MediaFolder(dataDirectory: serve.folder)
        )
        func call(_ paused: Bool) -> ServeCall {
            ServeCall(
                name: "control", method: "POST", target: "/v1/control",
                body: Data(#"{"paused":\#(paused)}"#.utf8)
            )
        }
        var times: [String: [Double]] = [:]
        func note(_ kind: String, _ body: () -> Void) {
            times[kind, default: []].append(Serve.took(body))
        }
        for round in 1...5 {
            note("pause in the app") { _ = try? control.update { $0.paused = true } }
            note("pause over the link") { _ = serve.socket.answer(call(true)) }
            note("resume over the link") { _ = serve.socket.answer(call(false)) }
            note("save") { insert(serve, round) }
            note("delete recent") {
                do {
                    let report = try deleter.deleteLast(minutes: 5)
                    if report.records.moments == 0 { print("NOTHING DELETED") }
                } catch { print("DELETE FAILED \(error)") }
            }
            usleep(500_000)
        }
        for (kind, values) in times.sorted(by: { $0.key < $1.key }) {
            let sorted = values.sorted()
            print(
                "STOP\t\(name)\t\(kind)\tmiddle ms \(Int(sorted[2]))\tslowest ms \(Int(sorted[4]))"
            )
        }
    }

    static func holds(_ folder: URL) async throws {
        let serve = try await Serve(folder)
        for call in serve.calls() {
            let stopped = LossFlag()
            let worst = LossWaits()
            let ended = DispatchSemaphore(value: 0)
            Thread.detachNewThread {
                var number = 0
                while !stopped.isSet {
                    number += 1
                    worst.add(Serve.took { insert(serve, number) } / 1_000)
                    usleep(2_000)
                }
                ended.signal()
            }
            usleep(50_000)
            var took: [Double] = []
            for _ in 0..<3 { took.append(Serve.took { _ = serve.socket.answer(call) }) }
            stopped.set()
            ended.wait()
            print(
                String(
                    format: "HOLD\t%@\tanswer ms %.0f\tlongest save ms %.0f", call.name as NSString,
                    took.sorted()[1], worst.longest * 1_000
                )
            )
        }
        serve.server.stop()
    }
}

final class LossFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
