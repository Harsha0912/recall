import CryptoKit
import Darwin
import Foundation
import RecallCore
import RecallKit

@testable import RecallServer
@testable import RecallStorage

enum ServeGauge {
    static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    static func cpu() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func ms(_ time: timeval) -> Double {
            Double(time.tv_sec) * 1_000 + Double(time.tv_usec) / 1_000
        }
        return ms(usage.ru_utime) + ms(usage.ru_stime)
    }
}

final class ServePeak: @unchecked Sendable {
    private let lock = NSLock()
    private var highest = ServeGauge.footprint()
    private var stopped = false
    private let group = DispatchGroup()

    init() {
        group.enter()
        Thread.detachNewThread { [self] in
            while !lock.withLock({ stopped }) {
                let now = ServeGauge.footprint()
                lock.withLock { highest = max(highest, now) }
                usleep(2_000)
            }
            group.leave()
        }
    }

    func finish() -> Double {
        lock.withLock { stopped = true }
        group.wait()
        return lock.withLock { max(highest, ServeGauge.footprint()) }
    }
}

struct ServeCall {
    let name: String
    let method: String
    let target: String
    let body: Data
    var repeats = 5
}

struct ServeSocket {
    let port: UInt16
    let token: String

    func open(_ call: ServeCall) -> Int32 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var on: Int32 = 1
        setsockopt(
            descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)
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
        guard connected == 0 else { fatalError("connect \(errno)") }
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
        request.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = write(descriptor, bytes.baseAddress! + sent, bytes.count - sent)
                guard count > 0 else { fatalError("write \(errno)") }
                sent += count
            }
        }
        return descriptor
    }

    func answer(_ call: ServeCall) -> Data {
        let descriptor = open(call)
        defer { close(descriptor) }
        var reply = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            guard count > 0 else { break }
            reply.append(contentsOf: buffer[0..<count])
        }
        guard let split = reply.range(of: Data("\r\n\r\n".utf8)) else { return Data() }
        return reply[split.upperBound...]
    }
}

struct Serve {
    let folder: URL
    let database: RecallDatabase
    let server: HTTPServer
    let queries: RecallQueries
    let socket: ServeSocket
    let now: Date

    init(_ folder: URL) async throws {
        self.folder = folder
        database = try Perf.open(folder)
        now = try PerfHistory.newest(database)
        let environment = ProcessInfo.processInfo.environment
        var filter = ShareFilter()
        if environment["PERF_HIDE"] == "1" {
            filter = ShareFilter(bundleIDs: ["test.Messages"], hosts: ["hidden.test"])
            let settings = [
                "claudeHiddenBundleIDs": ["test.Messages"], "claudeHiddenHosts": ["hidden.test"],
            ]
            try JSONEncoder().encode(settings)
                .write(to: folder.appendingPathComponent("config.json"))
        }
        queries = RecallQueries(
            database: database,
            searcher: ServiceSearch(database: database, engine: PerfEngine()),
            control: RecordingControl(dataDirectory: folder),
            dataDirectory: folder
        )
        server = HTTPServer(queries: queries, dataDirectory: folder, claudeHidden: filter)
        let port = try await server.start(port: UInt16.random(in: 20_000...60_000))
        guard let token = try ServerToken(dataDirectory: folder).read() else {
            fatalError("no token")
        }
        socket = ServeSocket(port: port, token: token)
    }

    func ago(_ days: Double) -> String {
        now.addingTimeInterval(-days * 86_400).ISO8601Format()
    }

    var end: String { now.addingTimeInterval(1).ISO8601Format() }

    func get(_ name: String, _ path: String, _ values: [String: String], repeats: Int = 5)
        -> ServeCall
    {
        var parts = URLComponents()
        parts.path = path
        parts.queryItems = values.sorted { $0.key < $1.key }
            .map { URLQueryItem(name: $0.key, value: $0.value) }
        let query = parts.percentEncodedQuery.map { $0.isEmpty ? "" : "?" + $0 } ?? ""
        return ServeCall(
            name: "GET " + name,
            method: "GET",
            target: path + query,
            body: Data(),
            repeats: repeats
        )
    }

    func tool(_ name: String, _ tool: String, _ values: [String: Any], repeats: Int = 5)
        -> ServeCall
    {
        let body: [String: Any] = [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": tool, "arguments": values],
        ]
        let data = try? JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
        return ServeCall(
            name: "MCP " + name,
            method: "POST",
            target: "/mcp",
            body: data ?? Data(),
            repeats: repeats
        )
    }

    func calls() -> [ServeCall] {
        let day = now.addingTimeInterval(-86_400).formatted(
            .iso8601.year().month().day().dateSeparator(.dash)
        )
        let everything = ago(4_000)
        let common = Ops.common
        let medium = Ops.medium
        let rare = Ops.rare
        return [
            get("health", "/v1/health", [:]),
            tool("context", "get_current_context", [:]),
            tool("context, project", "get_current_context", ["cwd": "/tmp/\(medium)"]),
            tool("activity, 2 hours", "get_recent_activity", ["since": ago(1.0 / 12), "until": end]),
            tool(
                "activity, everything", "get_recent_activity",
                ["since": everything, "until": end, "limit": 100], repeats: 2
            ),
            tool("timeline, 1 hour", "get_timeline", ["since": ago(1.0 / 24), "until": end]),
            tool(
                "timeline, everything, 1000", "get_timeline",
                ["since": everything, "until": end, "limit": 1_000]
            ),
            tool("transcript, 1 hour", "get_transcript", ["since": ago(1.0 / 24), "until": end]),
            tool(
                "transcript, everything, 2000", "get_transcript",
                ["since": everything, "until": end, "limit": 2_000]
            ),
            tool("transcript, last talk", "get_transcript", ["conversations": 1, "until": end]),
            tool(
                "transcript, 50 talks", "get_transcript", ["conversations": 50, "until": end]
            ),
            tool("digest, yesterday", "get_digest", ["date": day]),
            tool("web searches, 1 day", "get_web_searches", ["since": ago(1), "until": end]),
            tool(
                "web searches, everything", "get_web_searches",
                ["since": everything, "until": end, "limit": 100], repeats: 2
            ),
            tool("errors, 2 hours", "get_recent_errors", ["since": ago(1.0 / 12), "until": end]),
            tool("errors, 1 day", "get_recent_errors", ["since": ago(1), "until": end]),
            tool(
                "errors, 7 days", "get_recent_errors", ["since": ago(7), "until": end], repeats: 2
            ),
            tool(
                "errors, everything", "get_recent_errors",
                ["since": everything, "until": end, "limit": 20], repeats: 1
            ),
            tool("open threads, 4 hours", "get_open_threads", ["since": ago(4.0 / 24), "until": end]),
            tool("search, medium word", "search", ["q": medium]),
            tool("search, common word, 100", "search", ["q": common, "limit": 100], repeats: 3),
            tool("search, rare word, keyword", "search", ["q": rare, "mode": "keyword"]),
            tool("search, evidence", "search", ["q": medium, "format": "evidence"], repeats: 3),
            tool(
                "ask, short", "ask", ["q": "when did I read about \(medium) and \(rare)"],
                repeats: 3
            ),
            tool(
                "ask, long, 20", "ask",
                [
                    "q": "what did we decide about "
                        + [5, 80, 300, 900, 4_000].map { PerfText.words[$0] }
                        .joined(separator: " "),
                    "limit": 20,
                ],
                repeats: 2
            ),
            get("apps", "/v1/apps", [:], repeats: 3),
            get("speakers", "/v1/speakers", [:], repeats: 3),
            get("context at a time", "/v1/context", ["at": ago(0.01), "span": "600"]),
            get("frames, 1 hour", "/v1/frames", ["since": ago(1.0 / 24), "until": end]),
            get(
                "frames, everything, 1000", "/v1/frames",
                ["since": everything, "until": end, "limit": "1000"]
            ),
            get("activity, 1 day", "/v1/activity", ["since": ago(1), "until": end]),
            get(
                "timeline, everything, 1000", "/v1/timeline",
                ["since": everything, "until": end, "limit": "1000"]
            ),
        ]
    }

    var chosen: [ServeCall] {
        let only =
            ProcessInfo.processInfo.environment["PERF_ONLY"]?.split(separator: ";")
            .map(String.init) ?? []
        return calls().filter { call in
            only.isEmpty || only.contains { call.name.contains($0) }
        }
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(5).map { String(format: "%02x", $0) }.joined()
    }

    static func took(_ body: () -> Void) -> Double {
        let start = ContinuousClock.now
        body()
        return (ContinuousClock.now - start) / .milliseconds(1)
    }

    func costs() {
        print("SERVE\tname\tfirst ms\tmiddle ms\tslowest ms\tCPU ms\tMB before\tMB peak\tbytes\thash")
        for call in chosen {
            var reply = Data()
            let first = Self.took { reply = socket.answer(call) }
            let hash = Self.hash(reply)
            usleep(200_000)
            let before = ServeGauge.footprint()
            let peak = ServePeak()
            let cpu = ServeGauge.cpu()
            var later: [Double] = []
            var same = true
            for _ in 0..<call.repeats {
                later.append(Self.took { same = Self.hash(socket.answer(call)) == hash && same })
            }
            let used = (ServeGauge.cpu() - cpu) / Double(call.repeats)
            let highest = peak.finish()
            later.sort()
            print(
                String(
                    format: "SERVE\t%@\t%.1f\t%.1f\t%.1f\t%.1f\t%.1f\t%.1f\t%d\t%@%@",
                    call.name as NSString, first, later[later.count / 2], later[later.count - 1],
                    used, before, highest, reply.count, hash as NSString,
                    (same ? "" : " changes") as NSString
                )
            )
        }
    }

    func answers() async {
        for call in chosen where call.method == "GET" || !call.name.contains("context") {
            print("ANSWER\t\(call.name)\t\(Self.hash(socket.answer(call)))")
        }
        for (name, values) in [("context", [:]), ("context, project", ["cwd": "/tmp/\(Ops.medium)"])]
        {
            let text = try? queries.currentContext(QueryParameters(values, now: now))
            print("ANSWER\t\(name)\t\(Self.hash(Data((text ?? "failed").utf8)))")
        }
    }

    func watched(_ name: String, seconds: Double, _ body: () -> String) throws {
        let probe = PerfProbe()
        let other = try Perf.open(folder)
        Clean.saves(probe, app: database, other: other)
        usleep(400_000)
        let peak = ServePeak()
        let cpu = ServeGauge.cpu()
        var note = ""
        let ms = Self.took { note = body() }
        if ms < seconds * 1_000 { usleep(UInt32((seconds * 1_000 - ms) * 1_000)) }
        let used = ServeGauge.cpu() - cpu
        print(
            String(
                format: "LOAD\t%@\t%.0f ms\tCPU %.0f\tpeak MB %.0f\t%@",
                name as NSString, ms, used, peak.finish(), note as NSString
            )
        )
        for line in probe.finish() { print(line) }
    }

    func many(_ call: ServeCall, clients: Int, seconds: Double) -> String {
        let deadline = ContinuousClock.now + .seconds(seconds)
        let lock = NSLock()
        var waits: [Double] = []
        let group = DispatchGroup()
        for _ in 0..<clients {
            group.enter()
            Thread.detachNewThread {
                repeat {
                    let ms = Self.took { _ = socket.answer(call) }
                    lock.withLock { waits.append(ms) }
                } while ContinuousClock.now < deadline
                group.leave()
            }
        }
        group.wait()
        waits.sort()
        return String(
            format: "answers %d middle %.0f slowest %.0f",
            waits.count, waits[waits.count / 2], waits[waits.count - 1]
        )
    }

    func load() throws {
        try watched("nothing", seconds: 5) { "" }
        for call in chosen {
            _ = socket.answer(call)
            for clients in [1, 4] {
                try watched("\(call.name), \(clients) at once", seconds: 0) {
                    many(call, clients: clients, seconds: 4)
                }
            }
        }
    }

    func busy() -> Double {
        let start = ContinuousClock.now
        var last = start
        var cpu = ServeGauge.cpu()
        while ContinuousClock.now - last < .milliseconds(600) {
            usleep(50_000)
            let now = ServeGauge.cpu()
            if now - cpu > 15 { last = ContinuousClock.now }
            cpu = now
        }
        return (last - start) / .milliseconds(1)
    }

    func gone() throws {
        for call in chosen {
            let whole = Self.took { _ = socket.answer(call) }
            guard whole > 60 else { continue }
            for count in [1, 5] {
                usleep(500_000)
                let cpu = ServeGauge.cpu()
                let descriptors = (0..<count).map { _ in socket.open(call) }
                usleep(30_000)
                for descriptor in descriptors { close(descriptor) }
                let after = busy()
                print(
                    String(
                        format: "GONE\t%@\t%d quit\twhole answer %.0f ms\tstill busy %.0f ms\tCPU %.0f",
                        call.name as NSString, count, whole, after, ServeGauge.cpu() - cpu
                    )
                )
            }
        }
    }

    func plans() {
        for call in chosen {
            _ = PerfTrace.shared.take()
            PerfTrace.shared.start(database)
            _ = socket.answer(call)
            PerfTrace.shared.stop(database)
            let top = PerfTrace.shared.take().filter { $0.ms >= 5 }.prefix(4)
            guard !top.isEmpty else { continue }
            print("PLAN\t\(call.name)")
            for entry in top { Ops.show(entry, database) }
        }
    }

    static func run(_ step: String, _ folder: URL) async throws {
        let serve = try await Serve(folder)
        switch step {
        case "serve": serve.costs()
        case "serveanswers": await serve.answers()
        case "serveload": try serve.load()
        case "servegone": try serve.gone()
        case "serveplans": serve.plans()
        default: fatalError("unknown step")
        }
        serve.server.stop()
    }
}
