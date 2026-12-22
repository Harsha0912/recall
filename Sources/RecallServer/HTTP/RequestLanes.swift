import Foundation
import RecallKit

enum QuestionSize: Equatable, Sendable {
    case small
    case picture
    case big
    case search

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
                guard let name = call.params?.name, MCPTools.names.contains(name) else {
                    return nil
                }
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

    convenience init(cores: Int) {
        if #available(macOS 15.0, *) {
            self.init(turns: cores / 2, small: cores)
        } else {
            self.init(turns: cores / 2)
        }
    }

    init(turns: Int, small smallTurns: Int? = nil, usesOwnThreads: Bool = true) {
        small = RequestTurns(limit: smallTurns ?? turns - 1)
        picture = RequestTurns(limit: turns - 1)
        big = RequestTurns(limit: turns)
        searching = RequestTurns(limit: turns - 1)
        self.usesOwnThreads = usesOwnThreads
    }

    func start(_ work: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        if #available(macOS 15.0, *), usesOwnThreads {
            return Task(executorPreference: RequestThreads.shared) { await work() }
        }
        return Task { await work() }
    }

    func answer(
        _ size: QuestionSize?,
        _ work: @escaping @Sendable () async -> HTTPResponse
    ) async -> HTTPResponse {
        do {
            switch size {
            case .small: return try await small.whileHeld(work)
            case .picture: return try await picture.whileHeld(work)
            case .big: return try await big.whileHeld(work)
            case .search:
                return try await searching.whileHeld { try await self.big.whileHeld(work) }
            case nil: return await work()
            }
        } catch {
            return .error(APIError.busy)
        }
    }
}

@available(macOS 15.0, *)
final class RequestThreads: TaskExecutor {
    static let shared = RequestThreads()

    private let queue = DispatchQueue(
        label: "io.github.harsha0912.recall.server.requests",
        qos: .default,
        attributes: .concurrent
    )

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        let executor = asUnownedTaskExecutor()
        queue.async { job.runSynchronously(on: executor) }
    }
}
