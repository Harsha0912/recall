import Foundation
import Testing
import os

@testable import RecallServer

private final class Events: Sendable {
    private let list = OSAllocatedUnfairLock(initialState: [String]())

    func add(_ event: String) {
        list.withLock { $0.append(event) }
    }

    var all: [String] {
        list.withLock { $0 }
    }
}

private func emptyFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("mcp-drain-" + UUID().uuidString.prefix(8), isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
}

@Suite(.timeLimit(.minutes(5)))
struct MCPDrainTests {
    @Test func anIdleSessionFinishesAsSoonAsItIsAskedToStop() {
        let events = Events()
        let drain = MCPDrain { events.add("finish") }

        drain.stop(grace: 60)
        drain.stop(grace: 60)

        #expect(events.all == ["finish"])
        #expect(!drain.begin())
        #expect(events.all == ["finish"])
    }

    @Test func aBusySessionWritesItsReplyBeforeItFinishes() async throws {
        let folder = try emptyFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let events = Events()
        let drain = MCPDrain { events.add("finish") }
        var input = [
            #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"ping"}"#,
        ]

        await MCPStdio.run(
            MCPServer(nothingRecordedIn: folder),
            drain: drain,
            readLine: { input.isEmpty ? nil : input.removeFirst() },
            write: { reply in
                let text = String(decoding: reply, as: UTF8.self)
                events.add(text.contains(#""id":1"#) ? "reply 1" : "other reply")
                drain.stop(grace: 60)
            }
        )

        #expect(events.all == ["reply 1", "finish"])
        #expect(input.isEmpty)
    }

    @Test func aStuckRequestStillFinishesWhenTheGraceRunsOut() async {
        let events = Events()
        let (finished, signal) = AsyncStream.makeStream(of: Void.self)
        let drain = MCPDrain {
            events.add("finish")
            signal.yield()
        }
        let queue = DispatchQueue(label: "recall.mcp-drain-test")
        #expect(drain.begin())

        queue.suspend()
        drain.stop(grace: 0.05, queue: queue)

        #expect(events.all.isEmpty)
        queue.resume()
        var waiting = finished.makeAsyncIterator()
        #expect(await waiting.next() != nil)
        queue.sync {}
        #expect(events.all == ["finish"])
        drain.end()
        #expect(events.all == ["finish"])
    }

    @Test func aSessionThatIsNeverStoppedKeepsServing() async throws {
        let folder = try emptyFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let events = Events()
        let drain = MCPDrain { events.add("finish") }
        var input = [
            #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"ping"}"#,
        ]
        var replies = 0

        await MCPStdio.run(
            MCPServer(nothingRecordedIn: folder),
            drain: drain,
            readLine: { input.isEmpty ? nil : input.removeFirst() },
            write: { _ in replies += 1 }
        )

        #expect(replies == 2)
        #expect(events.all.isEmpty)
        #expect(drain.begin())
    }
}
