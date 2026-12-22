import Foundation
import RecallKit
import os

enum QuestionSize: Equatable, Sendable {
    case small
    case picture
    case big
    case search
    case image

    var takesTurn: Bool { self != .image }

    static let imageTools: Set<String> = [VisualTool.name, VisualCheckTool.name]

    static let searchTools: Set<String> = ["search", AskTool.name]

    static let bigTools: Set<String> = [
        "get_digest", "get_web_searches", "get_recent_activity",
        "get_recent_errors",
    ]

    static let bigPaths: Set<String> = [
        "/v1/digest", "/v1/apps", "/v1/activity", "/v1/searches", "/v1/speakers",
    ]

    static let smallPaths: Set<String> = [
        "/v1/timeline", "/v1/transcript", "/v1/frames", "/v1/context",
    ]

    private struct Call: Decodable {
        struct Parameters: Decodable {
            var name: String?
            var mode: String?

            private enum CodingKeys: String, CodingKey { case name, arguments, mode }

            init(from decoder: any Decoder) throws {
                let values = try? decoder.container(keyedBy: CodingKeys.self)
                name = try? values?.decode(String.self, forKey: .name)
                let arguments = try? values?.nestedContainer(
                    keyedBy: CodingKeys.self,
                    forKey: .arguments
                )
                mode = try? arguments?.decode(String.self, forKey: .mode)
            }
        }
        var method: String
        var params: Parameters?
    }

    private static func search(mode: String?) -> QuestionSize {
        mode == SearchMode.keyword.rawValue ? .big : .search
    }

    init?(of request: HTTPRequest) {
        switch request.method {
        case "GET" where request.path == "/v1/search":
            self = Self.search(mode: request.query["mode"])
        case "GET" where request.path == "/v1/frame":
            self = .picture
        case "GET" where Self.bigPaths.contains(request.path):
            self = .big
        case "GET" where Self.smallPaths.contains(request.path):
            self = .small
        case "POST" where request.path == "/mcp":
            guard let call = try? JSONDecoder().decode(Call.self, from: request.body) else {
                return nil
            }
            switch call.method {
            case "tools/call":
                guard let name = call.params?.name else { return nil }
                guard !Self.imageTools.contains(name) else {
                    self = .image
                    return
                }
                guard MCPTools.names.contains(name) else { return nil }
                if Self.searchTools.contains(name) {
                    self = Self.search(mode: name == "search" ? call.params?.mode : nil)
                } else {
                    self = Self.bigTools.contains(name) ? .big : .small
                }
            case "prompts/get":
                self = .big
            case "resources/read":
                self = .small
            default:
                return nil
            }
        default:
            return nil
        }
    }
}

final class RequestLanes: Sendable {
    static let shared = RequestLanes(cores: ProcessInfo.processInfo.activeProcessorCount)

    let small: RequestTurns
    let picture: RequestTurns
    let big: RequestTurns
    let searching: RequestTurns
    private let usesOwnThreads: Bool
    private let quick: RequestThreads
    private let questions: RequestThreads

    static var hasOwnThreads: Bool {
        if #available(macOS 15.0, *) { true } else { false }
    }

    convenience init(cores: Int, usesOwnThreads: Bool = RequestLanes.hasOwnThreads) {
        self.init(
            turns: cores / 2,
            small: usesOwnThreads ? cores : nil,
            usesOwnThreads: usesOwnThreads
        )
    }

    init(
        turns: Int,
        small smallTurns: Int? = nil,
        usesOwnThreads: Bool = true,
        quick: RequestThreads = .quick,
        questions: RequestThreads = .questions
    ) {
        let few = RequestTurns(limit: turns - 1)
        small = smallTurns.map { RequestTurns(limit: $0) } ?? few
        picture = few
        big = RequestTurns(limit: turns)
        searching = RequestTurns(limit: turns - 1)
        self.usesOwnThreads = usesOwnThreads
        self.quick = quick
        self.questions = questions
    }

    func start(_ work: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        if #available(macOS 15.0, *), usesOwnThreads {
            return Task(executorPreference: quick, priority: .medium) { await work() }
        }
        return Task(priority: .medium) { await work() }
    }

    func answer(
        _ size: QuestionSize?,
        _ work: @escaping @Sendable () async -> HTTPResponse
    ) async -> HTTPResponse {
        let trace = ServerTrace.current
        trace?.mark("server \(size.map { "\($0)" } ?? "no line") small \(small.counts) big \(big.counts) searching \(searching.counts)")
        let question: @Sendable () async -> HTTPResponse = { [self] in
            trace?.mark("server has its turn")
            return await onQuestionThreads(work)
        }
        do {
            switch size {
            case .small: return try await small.whileHeld(question)
            case .picture: return try await picture.whileHeld(question)
            case .big: return try await big.whileHeld(question)
            case .search:
                return try await searching.whileHeld { try await self.big.whileHeld(question) }
            case .image: return await question()
            case nil: return await work()
            }
        } catch {
            return .error(APIError.busy)
        }
    }
}

extension RequestLanes {
    private func onQuestionThreads(
        _ work: @escaping @Sendable () async -> HTTPResponse
    ) async -> HTTPResponse {
        guard #available(macOS 15.0, *), usesOwnThreads else { return await work() }
        return await withTaskExecutorPreference(questions) { await work() }
    }
}

final class RequestThreads: Sendable {
    private struct State {
        var waiting: [UnownedJob] = []
        var next = 0
        var running = 0

        mutating func take() -> UnownedJob? {
            guard next < waiting.count else {
                waiting.removeAll()
                next = 0
                running -= 1
                return nil
            }
            let job = waiting[next]
            next += 1
            if next >= 256 {
                waiting.removeFirst(next)
                next = 0
            }
            return job
        }
    }

    static let quick = RequestThreads(
        "requests",
        limit: ProcessInfo.processInfo.activeProcessorCount
    )
    static let questions = RequestThreads(
        "questions",
        limit: max(2, ProcessInfo.processInfo.activeProcessorCount - 1)
    )

    private let label: String
    private let limit: Int
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(_ name: String, limit: Int) {
        label = "io.github.harsha0912.recall.server." + name
        self.limit = limit
    }
}

@available(macOS 15.0, *)
extension RequestThreads: TaskExecutor {
    func run(_ work: @escaping @Sendable () -> Void) {
        DispatchQueue(label: label, qos: .default).async(execute: work)
    }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        let starts = state.withLock { state in
            state.waiting.append(job)
            guard state.running < limit else { return false }
            state.running += 1
            return true
        }
        guard starts else { return }
        DispatchQueue(label: label, qos: .default).async { self.run() }
    }

    private func run() {
        let executor = asUnownedTaskExecutor()
        while let job = state.withLock({ $0.take() }) {
            autoreleasepool { job.runSynchronously(on: executor) }
        }
    }
}
