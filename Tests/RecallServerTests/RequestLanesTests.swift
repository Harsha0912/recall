import Foundation
import RecallCore
import RecallKit
import RecallProcessTestSupport
import Testing
import os

@testable import RecallServer

private func request(_ method: String, _ path: String, _ body: String = "") -> HTTPRequest {
    HTTPRequest(method: method, path: path, body: Data(body.utf8))
}

private func call(_ method: String, _ tool: String? = nil) -> String {
    let params = tool.map { #","params":{"name":"\#($0)","arguments":{}}"# } ?? ""
    return #"{"jsonrpc":"2.0","id":1,"method":"\#(method)"\#(params)}"#
}

extension HTTPTimeouts {
    fileprivate static let patient = HTTPTimeouts(read: 300, handler: 300)
}

private final class Door: Sendable {
    private let opened = OSAllocatedUnfairLock(initialState: false)

    func open() { opened.withLock { $0 = true } }

    func wait() async {
        while !opened.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(5)) }
    }
}

private func holding(_ turns: RequestTurns, _ door: Door) async throws -> Task<Void, any Error> {
    let inside = OSAllocatedUnfairLock(initialState: false)
    let holder = Task {
        try await turns.whileHeld {
            inside.withLock { $0 = true }
            await door.wait()
        }
    }
    try await waitUntil("the turn to be taken") { inside.withLock { $0 } }
    return holder
}

private struct Asker {
    let socket: Int32

    init(_ text: String, port: UInt16) throws {
        socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        var timeout = timeval(tv_sec: 300, tv_usec: 0)
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var on: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var target = sockaddr_in()
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = port.bigEndian
        inet_pton(AF_INET, "127.0.0.1", &target.sin_addr)
        let connected = withUnsafePointer(to: &target) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { throw RawHTTP.ConnectFailed(code: errno) }
        send(text)
    }

    func send(_ text: String) {
        let bytes = Array(text.utf8)
        _ = bytes.withUnsafeBytes { Darwin.send(socket, $0.baseAddress, bytes.count, 0) }
    }

    func hangUp() { close(socket) }

    func read() -> String {
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = recv(socket, &buffer, buffer.count, 0)
            guard count > 0 else { break }
            received.append(contentsOf: buffer[0..<count])
        }
        close(socket)
        return String(decoding: received, as: UTF8.self)
    }

    func answer() async -> String {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread { continuation.resume(returning: read()) }
        }
    }
}

private let big = "GET /v1/digest HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
private let search = "GET /v1/search HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
private let small = "GET /v1/timeline HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
private let health = "GET /v1/health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"

@Test func questionsAreSortedByHowMuchTheyRead() {
    for path in ["/v1/digest", "/v1/activity", "/v1/apps"] {
        #expect(QuestionSize(of: request("GET", path)) == .big)
    }
    #expect(QuestionSize(of: request("GET", "/v1/frame")) == .picture)
    for path in ["/v1/timeline", "/v1/frames", "/v1/context"] {
        #expect(QuestionSize(of: request("GET", path)) == .small)
    }
    #expect(QuestionSize(of: request("GET", "/v1/search")) == .search)
    for tool in ["search", "ask"] {
        #expect(QuestionSize(of: request("POST", "/mcp", call("tools/call", tool))) == .search)
    }
    let exact =
        #"{"method":"tools/call","params":{"name":"search","arguments":{"mode":"keyword"}}}"#
    #expect(QuestionSize(of: request("POST", "/mcp", exact)) == .big)
    let words = HTTPRequest(method: "GET", path: "/v1/search", query: ["mode": "keyword"])
    #expect(QuestionSize(of: words) == .big)
    for tool in ["get_digest", "get_recent_errors"] {
        #expect(QuestionSize(of: request("POST", "/mcp", call("tools/call", tool))) == .big)
        #expect(QuestionSize(of: request("POST", "/mcp", call(#"tools\/call"#, tool))) == .big)
    }
    #expect(
        QuestionSize(of: request("POST", "/mcp", call("tools/call", "get_transcript"))) == .small
    )
    let odd = #"{"method":"resources/read","params":{"uri":"recall://context/current","name":5}}"#
    #expect(QuestionSize(of: request("POST", "/mcp", odd)) == .small)
    for name in MCPTools.names {
        #expect(QuestionSize(of: request("POST", "/mcp", call("tools/call", name))) != nil)
    }
}

@Test func controlImagesAndGreetingsNeverWaitForATurn() {
    for path in ["/v1/health", "/v1/recording", "/ui/", "/"] {
        #expect(QuestionSize(of: request("GET", path)) == nil)
    }
    #expect(QuestionSize(of: request("POST", "/v1/control", #"{"callMode":true}"#)) == nil)
    for tool in [VisualTool.name, VisualCheckTool.name] {
        let size = QuestionSize(of: request("POST", "/mcp", call("tools/call", tool)))
        #expect(size == .image)
        #expect(size?.takesTurn == false)
    }
    #expect(QuestionSize(of: request("POST", "/mcp", call("tools/call", "unknown"))) == nil)
    for method in ["initialize", "ping", "tools/list", "notifications/initialized"] {
        #expect(QuestionSize(of: request("POST", "/mcp", call(method))) == nil)
    }
    #expect(QuestionSize(of: request("POST", "/mcp", "not json")) == nil)
}

@Test func onlyTheAllowedNumberOfQuestionsRunAtOnce() async throws {
    let turns = RequestTurns(limit: 2)
    let running = OSAllocatedUnfairLock(initialState: (now: 0, most: 0, done: 0))
    try await withThrowingTaskGroup(of: Void.self) { group in
        for _ in 0..<20 {
            group.addTask {
                try await turns.whileHeld {
                    running.withLock {
                        $0.now += 1
                        $0.most = max($0.most, $0.now)
                    }
                    try? await Task.sleep(for: .milliseconds(5))
                    running.withLock {
                        $0.now -= 1
                        $0.done += 1
                    }
                }
            }
        }
        try await group.waitForAll()
    }
    let result = running.withLock { $0 }
    #expect(result.most == 2)
    #expect(result.done == 20)
    #expect(turns.waitingCount == 0)
}

@Test func aCancelledQuestionLeavesTheLineAndNeverRuns() async throws {
    let turns = RequestTurns(limit: 1)
    let door = Door()
    defer { door.open() }
    let ran = OSAllocatedUnfairLock(initialState: 0)
    let holder = try await holding(turns, door)
    let first = Task { try await turns.whileHeld { ran.withLock { $0 += 1 } } }
    try await waitUntil("one waiting question") { turns.waitingCount == 1 }
    first.cancel()
    await #expect(throws: CancellationError.self) { try await first.value }
    #expect(turns.waitingCount == 0)
    door.open()
    try await holder.value
    try await turns.whileHeld { ran.withLock { $0 += 10 } }
    #expect(ran.withLock { $0 } == 10)
}

@Test(arguments: [true, false])
func smallQuestionsAndHealthAnswerWhileEveryBigTurnIsTaken(ownThreads: Bool) async throws {
    let lanes = RequestLanes(turns: 2, usesOwnThreads: ownThreads)
    let door = Door()
    defer { door.open() }
    let server = HTTPListener(timeouts: .patient, lanes: lanes) { request in
        if request.path == "/v1/digest" { await door.wait() }
        return .json(["path": request.path])
    }
    let port = try await server.start(port: 0)
    defer { server.stop() }
    let waiting = try (0..<6).map { _ in try Asker(big, port: port) }
    try await waitUntil("4 waiting questions") { lanes.big.waitingCount == 4 }

    #expect(try await Asker(health, port: port).answer().hasPrefix("HTTP/1.1 200"))
    #expect(try await Asker(small, port: port).answer().hasPrefix("HTTP/1.1 200"))

    door.open()
    for asker in waiting { #expect(await asker.answer().hasPrefix("HTTP/1.1 200")) }
    #expect(lanes.big.waitingCount == 0)
}

@Test func hangingUpLeavesTheLineAndStopsARunningQuestion() async throws {
    let lanes = RequestLanes(turns: 1)
    let started = OSAllocatedUnfairLock(initialState: 0)
    let stopped = OSAllocatedUnfairLock(initialState: 0)
    let server = HTTPListener(timeouts: .patient, lanes: lanes) { _ in
        started.withLock { $0 += 1 }
        while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
        stopped.withLock { $0 += 1 }
        return .json(["ok": true])
    }
    let port = try await server.start(port: 0)
    defer { server.stop() }
    let running = try Asker(big, port: port)
    try await waitUntil("the questions to start") { started.withLock { $0 } == 1 }
    let waiting = try Asker(big, port: port)
    try await waitUntil("one waiting question") { lanes.big.waitingCount == 1 }

    waiting.hangUp()
    try await waitUntil("an empty line") { lanes.big.waitingCount == 0 }
    #expect(stopped.withLock { $0 } == 0)
    running.hangUp()
    try await waitUntil("the question to stop") { stopped.withLock { $0 } == 1 }
    #expect(started.withLock { $0 } == 1)
}

@Test func aQuestionThatWaitsTooLongIsToldToTryAgain() async throws {
    let lanes = RequestLanes(turns: 1)
    let door = Door()
    defer { door.open() }
    let held = try await holding(lanes.big, door)
    let ran = OSAllocatedUnfairLock(initialState: 0)
    let server = HTTPListener(timeouts: HTTPTimeouts(read: 300, handler: 0.5), lanes: lanes) {
        request in
        if request.path == "/v1/digest" { ran.withLock { $0 += 1 } }
        return .json(["ok": true])
    }
    let port = try await server.start(port: 0)
    defer { server.stop() }

    let answer = try await Asker(big, port: port).answer()

    #expect(answer.hasPrefix("HTTP/1.1 503"))
    #expect(answer.contains("busy"))
    #expect(answer.contains("Try again"))
    try await waitUntil("an empty line") { lanes.big.waitingCount == 0 }
    door.open()
    try await held.value
    #expect(ran.withLock { $0 } == 0)
}

@Test func anAppHiddenWhileAQuestionWaitsIsLeftOutOfTheAnswer() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let lanes = RequestLanes(turns: 1)
    let door = Door()
    defer { door.open() }
    let held = try await holding(lanes.big, door)
    let claude = test.queries.hiding(ShareFilter())
    let bound = OSAllocatedUnfairLock(initialState: UInt16(0))
    let token = test.token
    let page = SearchPageRoutes(readToken: { token }, pageToken: { _ in "page" })
    let router = Router(
        queries: test.queries,
        claude: claude,
        mcp: MCPServer(queries: claude),
        requestGuard: RequestGuard(
            port: { bound.withLock { $0 } },
            allowedOrigins: [],
            token: { token },
            readOnlyToken: { _ in "page" }
        ),
        searchPage: page
    )
    let server = HTTPListener(timeouts: .patient, lanes: lanes) { await router.respond(to: $0) }
    let port = try await server.start(port: 0)
    bound.withLock { $0 = port }
    defer { server.stop() }
    let headers = "Host: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(token)\r\n"
    let body = call("tools/call", "get_recent_activity")
    let asked = [
        try Asker("GET /v1/apps HTTP/1.1\r\n\(headers)\r\n", port: port),
        try Asker(
            "POST /mcp HTTP/1.1\r\n\(headers)Content-Length: \(body.utf8.count)\r\n\r\n\(body)",
            port: port
        ),
    ]
    try await waitUntil("2 waiting questions") { lanes.big.waitingCount == 2 }

    try Data(#"{"claudeHiddenBundleIDs":["com.apple.Safari"]}"#.utf8)
        .write(to: ConfigFile.url(in: test.folder), options: .atomic)
    door.open()
    try await held.value

    for asker in asked {
        let answer = await asker.answer()
        #expect(answer.hasPrefix("HTTP/1.1 200"))
        #expect(answer.contains("Notes"))
        #expect(!answer.contains("Safari"))
    }
}

@Test func asManySmallQuestionsRunAtOnceAsThereAreCores() async throws {
    guard #available(macOS 15.0, *) else { return }
    let lanes = RequestLanes(cores: 6)
    let door = Door()
    defer { door.open() }
    let started = OSAllocatedUnfairLock(initialState: 0)
    let server = HTTPListener(timeouts: .patient, lanes: lanes) { _ in
        started.withLock { $0 += 1 }
        await door.wait()
        return .json(["ok": true])
    }
    let port = try await server.start(port: 0)
    defer { server.stop() }
    let askers = try (0..<8).map { _ in try Asker(small, port: port) }
    try await waitUntil("2 waiting questions") { lanes.small.waitingCount == 2 }
    try await waitUntil("the questions to start") { started.withLock { $0 } == 6 }
    door.open()
    for asker in askers { #expect(await asker.answer().hasPrefix("HTTP/1.1 200")) }
}

@Test func withoutTheirOwnThreadsQuestionsLeaveOneForRecording() {
    for cores in 3...24 {
        let lanes = RequestLanes(cores: cores, usesOwnThreads: false)
        #expect(lanes.picture === lanes.small)
        #expect(lanes.small.limit + lanes.big.limit < cores)
        #expect(lanes.searching.limit <= lanes.big.limit)
    }
    let own = RequestLanes(cores: 6, usesOwnThreads: true)
    #expect(own.small.limit == 6)
    #expect(own.picture.limit == 2)
    #expect(own.big.limit == 3)
}

@Test func healthAnswersWhileQuestionsKeepEveryCoreBusy() async throws {
    guard #available(macOS 15.0, *) else { return }
    let cores = ProcessInfo.processInfo.activeProcessorCount
    let state = OSAllocatedUnfairLock(initialState: (held: true, started: 0, gaveUp: 0))
    let lanes = RequestLanes(
        turns: 1,
        small: cores + 2,
        quick: RequestThreads("busy-test", limit: cores),
        questions: RequestThreads("busy-test-questions", limit: max(2, cores - 1))
    )
    let server = HTTPListener(timeouts: .patient, lanes: lanes) { request in
        guard request.path == "/v1/timeline" else { return .json(["ok": true]) }
        state.withLock { $0.started += 1 }
        let end = ContinuousClock.now + .seconds(180)
        while state.withLock({ $0.held }), ContinuousClock.now < end {}
        state.withLock { if $0.held { $0.gaveUp += 1 } }
        return .json(["ok": true])
    }
    let port = try await server.start(port: 0)
    defer { server.stop() }
    defer { state.withLock { $0.held = false } }
    let answers = try await withCheckedThrowingContinuation {
        (done: CheckedContinuation<[String], any Error>) in
        Thread.detachNewThread {
            let result = Result {
                let askers = try (0..<cores + 2).map { _ in try Asker(small, port: port) }
                try waitOnThisThread("the questions to start") {
                    state.withLock { $0.started >= max(1, cores / 2) }
                }
                let answer = try Asker(health, port: port).read()
                state.withLock { $0.held = false }
                return [answer] + askers.map { $0.read() }
            }
            done.resume(with: result)
        }
    }
    #expect(state.withLock { $0.gaveUp } == 0)
    #expect(answers.count == cores + 3)
    for answer in answers { #expect(answer.hasPrefix("HTTP/1.1 200")) }
}

@Test func questionsAreAnsweredWhileEverySharedThreadIsBusy() async throws {
    guard #available(macOS 15.0, *) else { return }
    let server = HTTPListener(timeouts: .patient, lanes: RequestLanes(turns: 1)) { _ in
        .json(["ok": true])
    }
    let port = try await server.start(port: 0)
    defer { server.stop() }
    let count = ProcessInfo.processInfo.activeProcessorCount * 2
    let state = OSAllocatedUnfairLock(initialState: (held: true, started: 0, gaveUp: 0))
    let answers = try await withCheckedThrowingContinuation {
        (done: CheckedContinuation<[String], any Error>) in
        Thread.detachNewThread {
            for _ in 0..<count {
                Task {
                    state.withLock { $0.started += 1 }
                    let end = ContinuousClock.now + .seconds(180)
                    while state.withLock({ $0.held }), ContinuousClock.now < end {}
                    state.withLock { if $0.held { $0.gaveUp += 1 } }
                }
            }
            let result = Result {
                try waitOnThisThread("the shared threads to be busy") {
                    state.withLock { $0.started >= count / 2 || $0.gaveUp > 0 }
                }
                return try [small, big, search].map { try Asker($0, port: port).read() }
            }
            state.withLock { $0.held = false }
            done.resume(with: result)
        }
    }
    #expect(state.withLock { $0.gaveUp } == 0)
    for answer in answers { #expect(answer.hasPrefix("HTTP/1.1 200")) }
}

@Test func requestThreadsNeverRunMoreThanTheirLimitAtOnce() async throws {
    guard #available(macOS 15.0, *) else { return }
    let threads = RequestThreads("limit-test", limit: 3)
    let running = OSAllocatedUnfairLock(initialState: (now: 0, most: 0, done: 0))
    let tasks = (0..<200).map { _ in
        Task(executorPreference: threads) {
            for _ in 0..<2 {
                running.withLock {
                    $0.now += 1
                    $0.most = max($0.most, $0.now)
                }
                usleep(500)
                running.withLock { $0.now -= 1 }
                await Task.yield()
            }
            running.withLock { $0.done += 1 }
        }
    }
    for task in tasks { await task.value }
    #expect(running.withLock { $0.most } <= 3)
    #expect(running.withLock { $0.done } == 200)
}

@Test func aHundredQuestionsAtOnceAreAllAnswered() async throws {
    let lanes = RequestLanes(turns: 2)
    let running = OSAllocatedUnfairLock(initialState: (now: 0, most: 0))
    let server = HTTPListener(timeouts: .patient, lanes: lanes) { _ in
        running.withLock {
            $0.now += 1
            $0.most = max($0.most, $0.now)
        }
        try? await Task.sleep(for: .milliseconds(5))
        running.withLock { $0.now -= 1 }
        return .json(["ok": true])
    }
    let port = try await server.start(port: 0)
    defer { server.stop() }
    let askers = try (0..<100).map { _ in try Asker(big, port: port) }
    var answered = 0
    for asker in askers where await asker.answer().hasPrefix("HTTP/1.1 200") { answered += 1 }
    #expect(answered == 100)
    #expect(running.withLock { $0.most } <= 2)
    #expect(lanes.big.waitingCount == 0)
}

@Test func searchesThatNeverFinishLeaveATurnForOtherBigQuestions() async throws {
    let lanes = RequestLanes(turns: 2)
    let door = Door()
    defer { door.open() }
    let server = HTTPListener(timeouts: .patient, lanes: lanes) { request in
        if request.path == "/v1/search" { await door.wait() }
        return .json(["ok": true])
    }
    let port = try await server.start(port: 0)
    defer { server.stop() }
    let stuck = try (0..<4).map { _ in try Asker(search, port: port) }
    try await waitUntil("3 waiting questions") { lanes.searching.waitingCount == 3 }
    #expect(try await Asker(big, port: port).answer().hasPrefix("HTTP/1.1 200"))
    door.open()
    for asker in stuck { #expect(await asker.answer().hasPrefix("HTTP/1.1 200")) }
}

@Test func cancellingWhileATurnIsHandedOverNeverLosesOrDoublesIt() async throws {
    let turns = RequestTurns(limit: 2)
    let running = OSAllocatedUnfairLock(initialState: (now: 0, most: 0))
    await withTaskGroup(of: Void.self) { group in
        for index in 0..<2_000 {
            group.addTask {
                let question = Task {
                    try await turns.whileHeld {
                        running.withLock {
                            $0.now += 1
                            $0.most = max($0.most, $0.now)
                        }
                        await Task.yield()
                        running.withLock { $0.now -= 1 }
                    }
                }
                if index % 2 == 0 {
                    if index % 4 == 0 { await Task.yield() }
                    question.cancel()
                }
                _ = await question.result
            }
        }
    }
    #expect(running.withLock { $0.most } <= 2)
    #expect(running.withLock { $0.now } == 0)
    #expect(turns.waitingCount == 0)
    let door = Door()
    defer { door.open() }
    let holders = [try await holding(turns, door), try await holding(turns, door)]
    let third = Task { try await turns.whileHeld {} }
    try await waitUntil("one waiting question") { turns.waitingCount == 1 }
    door.open()
    for holder in holders { try await holder.value }
    try await third.value
}

@Test func anAppThatKeepsSendingStillGetsOneAnswer() async throws {
    let lanes = RequestLanes(turns: 1)
    let door = Door()
    defer { door.open() }
    let server = HTTPListener(timeouts: .patient, lanes: lanes) { _ in
        await door.wait()
        return .json(["ok": true])
    }
    let port = try await server.start(port: 0)
    defer { server.stop() }
    let asker = try Asker(big + big + big, port: port)
    for _ in 0..<20 { asker.send(big) }
    try await Task.sleep(for: .milliseconds(100))
    door.open()
    let answer = await asker.answer()
    #expect(answer.components(separatedBy: "HTTP/1.1 200").count == 2)
}

@Test func busyRequestsLeaveTheSharedThreadsFree() async throws {
    guard #available(macOS 15.0, *) else { return }
    let count = ProcessInfo.processInfo.activeProcessorCount
    let state = OSAllocatedUnfairLock(initialState: (held: true, started: 0, gaveUp: 0))
    let lanes = RequestLanes(turns: 1, quick: RequestThreads("held-test", limit: count))
    let server = HTTPListener(timeouts: .patient, lanes: lanes) { _ in
        state.withLock { $0.started += 1 }
        let end = ContinuousClock.now + .seconds(180)
        while state.withLock({ $0.held }), ContinuousClock.now < end { usleep(5_000) }
        state.withLock { if $0.held { $0.gaveUp += 1 } }
        return .json(["ok": true])
    }
    let port = try await server.start(port: 0)
    defer { server.stop() }
    defer { state.withLock { $0.held = false } }
    let askers = try (0..<count).map { _ in try Asker(health, port: port) }
    try await waitUntil("the questions to start") {
        state.withLock { $0.started >= count || $0.gaveUp > 0 }
    }
    for _ in 0..<count { await Task {}.value }
    let gaveUp = state.withLock { state in
        state.held = false
        return state.gaveUp
    }
    #expect(gaveUp == 0)
    for asker in askers { #expect(await asker.answer().hasPrefix("HTTP/1.1 200")) }
}

@Test func requestsThatMustBeRefusedDontWaitInLine() async throws {
    let lanes = RequestLanes(turns: 1)
    let test = try await TestServer.start(lanes: lanes)
    defer { test.stop() }
    let door = Door()
    defer { door.open() }
    let holders = [
        try await holding(lanes.big, door), try await holding(lanes.small, door),
        try await holding(lanes.searching, door),
    ]
    let own = "Host: 127.0.0.1:\(test.port)\r\n"
    let key = "Authorization: Bearer \(test.token)\r\n"
    for path in ["/v1/search?q=budget", "/v1/apps", "/v1/timeline"] {
        for (headers, status) in [
            ("Host: evil.example\r\n" + key, 403),
            (own + key + "Origin: https://evil.example\r\n", 403), (own, 401),
            (own + "Authorization: Bearer wrong\r\n", 401),
        ] {
            let answer = try await Asker(
                "GET \(path) HTTP/1.1\r\n\(headers)\r\n",
                port: test.port
            ).answer()
            #expect(answer.hasPrefix("HTTP/1.1 \(status)"))
            #expect(!answer.contains("Access-Control-Allow-Origin"))
        }
    }
    let allowed = try Asker("GET /v1/apps HTTP/1.1\r\n\(own)\(key)\r\n", port: test.port)
    try await waitUntil("one waiting question") { lanes.big.waitingCount == 1 }
    door.open()
    for holder in holders { try await holder.value }
    #expect(await allowed.answer().hasPrefix("HTTP/1.1 200"))
}

@Test func aMovedHistoryIsToldAtOnceWhileEveryTurnIsTaken() async throws {
    let lanes = RequestLanes.forOneTest()
    let test = try await TestServer.start(lanes: lanes)
    defer { test.stop() }
    let aside = test.folder.appendingPathExtension("aside")
    defer { try? FileManager.default.removeItem(at: aside) }
    let door = Door()
    defer { door.open() }
    var holders: [Task<Void, any Error>] = []
    for _ in 0..<lanes.big.limit { holders.append(try await holding(lanes.big, door)) }
    try FileManager.default.moveItem(at: test.folder, to: aside)
    for (host, status) in [("127.0.0.1:\(test.port)", 503), ("evil.example", 403)] {
        let answer = try await Asker(
            "GET /v1/apps HTTP/1.1\r\nHost: \(host)\r\n"
                + "Authorization: Bearer \(test.token)\r\n\r\n",
            port: test.port
        ).answer()
        #expect(answer.hasPrefix("HTTP/1.1 \(status)"))
        #expect(answer.contains("history_moved") == (status == 503))
        #expect(!answer.contains("Safari"))
    }
    #expect(lanes.big.waitingCount == 0)
    door.open()
    for holder in holders { try await holder.value }
}

@Test func aRemoteRequestThatMustBeRefusedDoesntWaitInLine() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let aside = test.folder.appendingPathExtension("aside")
    defer { try? FileManager.default.removeItem(at: aside) }
    let (pairing, token) = RemotePairing.create(fullImages: false)
    let bound = OSAllocatedUnfairLock(initialState: UInt16(0))
    let remote = RemoteMCP(
        queries: test.queries,
        pairing: pairing,
        available: { true },
        publicHost: { "127.0.0.1:\(bound.withLock { $0 })" }
    )
    defer { remote.stop() }
    let lanes = RequestLanes(turns: 1)
    let server = HTTPListener(timeouts: .patient, lanes: lanes, refusal: { remote.refusal(of: $0) })
    {
        await remote.respond($0)
    }
    let port = try await server.start(port: 0)
    bound.withLock { $0 = port }
    defer { server.stop() }
    let door = Door()
    defer { door.open() }
    let holder = try await holding(lanes.big, door)
    let body = call("tools/call", "get_recent_activity")
    func message(_ key: String, host: String) -> String {
        "POST /mcp HTTP/1.1\r\nHost: \(host)\r\nAuthorization: Bearer \(key)\r\n"
            + "Content-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
    }
    let own = "127.0.0.1:\(port)"
    let other = RemotePairing.create(fullImages: false).1
    let wrongKey = try await Asker(message(other, host: own), port: port).answer()
    #expect(wrongKey.hasPrefix("HTTP/1.1 401"))
    let wrongHost = try await Asker(message(token, host: "evil.example"), port: port).answer()
    #expect(wrongHost.hasPrefix("HTTP/1.1 403"))
    let allowed = try Asker(message(token, host: own), port: port)
    try await waitUntil("one waiting question") { lanes.big.waitingCount == 1 }
    door.open()
    try await holder.value
    let answer = await allowed.answer()
    #expect(answer.hasPrefix("HTTP/1.1 200"))
    #expect(answer.contains("Notes"))

    let closed = Door()
    defer { closed.open() }
    let second = try await holding(lanes.big, closed)
    try FileManager.default.moveItem(at: test.folder, to: aside)
    let moved = try await Asker(message(token, host: own), port: port).answer()
    #expect(moved.hasPrefix("HTTP/1.1 503"))
    #expect(moved.contains("history_moved") && !moved.contains("Notes"))
    #expect(lanes.big.waitingCount == 0)
    closed.open()
    try await second.value
}

private enum RemoteChange: CaseIterable, Sendable {
    case none, revoked, revokedWithoutSession, sessionsEnded, sessionDeleted, historyMoved

    var status: Int {
        switch self {
        case .none: 200
        case .revoked, .revokedWithoutSession: 401
        case .sessionsEnded, .sessionDeleted: 404
        case .historyMoved: 503
        }
    }
}

@Test(arguments: RemoteChange.allCases)
private func remoteAccessTakenAwayWhileAQuestionWaitsCounts(change: RemoteChange) async throws {
    let fixture = try await VisualFixture.make()
    defer { fixture.remove() }
    let aside = fixture.folder.appendingPathExtension("aside")
    defer { try? FileManager.default.removeItem(at: aside) }
    let (pairing, token) = RemotePairing.create(fullImages: false)
    let bound = OSAllocatedUnfairLock(initialState: UInt16(0))
    let remote = RemoteMCP(
        queries: fixture.queries(),
        pairing: pairing,
        available: { true },
        origin: fixture.origin,
        publicHost: { "127.0.0.1:\(bound.withLock { $0 })" }
    )
    defer { remote.stop() }
    let lanes = RequestLanes(turns: 2)
    let server = HTTPListener(timeouts: .patient, lanes: lanes, refusal: { remote.refusal(of: $0) })
    {
        await remote.respond($0)
    }
    let port = try await server.start(port: 0)
    bound.withLock { $0 = port }
    defer { server.stop() }
    func message(_ method: String, _ body: String, session: String? = nil) -> String {
        "\(method) /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(token)\r\n"
            + "Content-Type: application/json\r\n"
            + (session.map { "Mcp-Session-Id: \($0)\r\n" } ?? "")
            + "Content-Length: \(body.utf8.count)\r\n\r\n\(body)"
    }
    var session: String?
    if change != .revokedWithoutSession {
        let hello =
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#
        let greeting = try await Asker(message("POST", hello), port: port).answer()
        let header = greeting.components(separatedBy: "\r\n")
            .first { $0.lowercased().hasPrefix("mcp-session-id: ") }
        session = String(try #require(header).dropFirst("mcp-session-id: ".count))
    }
    let door = Door()
    defer { door.open() }
    let holders = [try await holding(lanes.big, door), try await holding(lanes.big, door)]
    let question = call("tools/call", "get_recent_activity")
    let asker = try Asker(message("POST", question, session: session), port: port)
    try await waitUntil("one waiting question") { lanes.big.waitingCount == 1 }

    switch change {
    case .none: break
    case .revoked, .revokedWithoutSession: remote.revoke()
    case .sessionsEnded: remote.invalidateSessions()
    case .historyMoved: try FileManager.default.moveItem(at: fixture.folder, to: aside)
    case .sessionDeleted:
        let ended = try await Asker(message("DELETE", "", session: session), port: port).answer()
        #expect(ended.hasPrefix("HTTP/1.1 204"))
    }
    #expect(lanes.big.waitingCount == 1)
    door.open()
    for holder in holders { try await holder.value }

    let answer = await asker.answer()
    #expect(answer.hasPrefix("HTTP/1.1 \(change.status)"))
    #expect(answer.contains("history_moved") == (change == .historyMoved))
    #expect(answer.contains("Sketch") == (change == .none))
    #expect(answer.contains("Canvas") == (change == .none))
}

private enum LocalChange: CaseIterable, Sendable {
    case none, portGone, tokenGone, tokenReplaced, historyMoved

    var status: Int {
        switch self {
        case .none: 200
        case .portGone, .tokenGone, .tokenReplaced: 401
        case .historyMoved: 503
        }
    }
}

@Test(arguments: LocalChange.allCases)
private func localAccessTakenAwayWhileAQuestionWaitsCounts(change: LocalChange) async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let aside = test.folder.appendingPathExtension("aside")
    defer { try? FileManager.default.removeItem(at: aside) }
    let bound = OSAllocatedUnfairLock(initialState: UInt16?.none)
    let token = OSAllocatedUnfairLock(initialState: String?.some(test.token))
    let page = SearchPageRoutes(readToken: { token.withLock { $0 } }, pageToken: { _ in "page" })
    let router = Router(
        queries: test.queries,
        claude: test.queries,
        mcp: MCPServer(queries: test.queries),
        requestGuard: RequestGuard(
            port: { bound.withLock { $0 } },
            allowedOrigins: [],
            token: { token.withLock { $0 } },
            readOnlyToken: { _ in "page" }
        ),
        searchPage: page
    )
    let lanes = RequestLanes(turns: 2)
    let server = HTTPListener(timeouts: .patient, lanes: lanes, refusal: { router.refusal(of: $0) })
    {
        await router.respond(to: $0)
    }
    let port = try await server.start(port: 0)
    bound.withLock { $0 = port }
    defer { server.stop() }
    let door = Door()
    defer { door.open() }
    let holders = [try await holding(lanes.big, door), try await holding(lanes.big, door)]
    let headers = "Host: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(test.token)\r\n"
    let body = call("tools/call", "get_recent_activity")
    let askers = [
        try Asker("GET /v1/apps HTTP/1.1\r\n\(headers)\r\n", port: port),
        try Asker(
            "POST /mcp HTTP/1.1\r\n\(headers)Content-Length: \(body.utf8.count)\r\n\r\n\(body)",
            port: port
        ),
    ]
    try await waitUntil("2 waiting questions") { lanes.big.waitingCount == 2 }

    switch change {
    case .none: break
    case .portGone: bound.withLock { $0 = nil }
    case .tokenGone: token.withLock { $0 = nil }
    case .tokenReplaced: token.withLock { $0 = "another" }
    case .historyMoved: try FileManager.default.moveItem(at: test.folder, to: aside)
    }
    door.open()
    for holder in holders { try await holder.value }

    for asker in askers {
        let answer = await asker.answer()
        #expect(answer.hasPrefix("HTTP/1.1 \(change.status)"))
        #expect(answer.contains("history_moved") == (change == .historyMoved))
        #expect(answer.contains("Notes") == (change == .none))
        #expect(answer.contains("Safari") == (change == .none))
    }
}
