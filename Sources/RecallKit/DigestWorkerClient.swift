import Foundation
import RecallCore
import RecallEmbeddings

public protocol DigestModelSession: Sendable {
    var modelID: String { get }
    func prepare() async throws
    func generate(system: String, user: String, maxTokens: Int, timeout: Duration) async throws
        -> DigestGeneration
    func stop() async
}

public enum DigestWorkerError: Error, Equatable, CustomStringConvertible {
    case cannotStart(String)
    case crashed(signal: Int32)
    case exited(status: Int32)
    case timedOut(seconds: Int)
    case badReply(String)
    case failed(String)

    init(_ error: any Error) {
        switch error as? EmbeddingWorkerError {
        case .cannotStart(let reason): self = .cannotStart(reason)
        case .crashed(let signal): self = .crashed(signal: signal)
        case .exited(let status): self = .exited(status: status)
        case .timedOut(let seconds): self = .timedOut(seconds: seconds)
        case .badReply(let line): self = .badReply(line)
        case .failed(let message): self = .failed(message)
        case nil: self = .failed(String(describing: error))
        }
    }

    public var description: String {
        switch self {
        case .cannotStart(let reason): "The digest worker could not start: \(reason)"
        case .crashed(let signal): "The digest worker crashed (signal \(signal))."
        case .exited(let status): "The digest worker quit with status \(status)."
        case .timedOut(let seconds): "The digest worker gave no answer in \(seconds) s."
        case .badReply(let line): "The digest worker sent something unreadable: \(line.prefix(80))"
        case .failed(let message): "The digest worker failed: \(message)"
        }
    }
}

public actor DigestWorkerClient: DigestModelSession {
    public nonisolated let modelID: String
    private let launch: EmbeddingWorkerLaunch
    private var worker: WorkerProcess?

    public init(modelID: String, launch: EmbeddingWorkerLaunch) {
        self.modelID = modelID
        self.launch = launch
    }

    public static func recallDigestWorker(
        executable: URL,
        tier: HardwareTier,
        parentEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> DigestWorkerClient {
        DigestWorkerClient(
            modelID: DigestModel.forTier(tier).id,
            launch: EmbeddingWorkerLaunch(
                executable: executable,
                arguments: ["digest", "worker", "--tier", tier.rawValue],
                environment: parentEnvironment.filter {
                    EmbeddingWorkerLaunch.passedThroughEnvironment.contains($0.key)
                },
                prepareTimeout: .seconds(60 * 60)
            )
        )
    }

    public var workerProcessIdentifier: Int32? { worker?.processIdentifier }

    public func prepare() async throws {
        _ = try await runningWorker()
    }

    public func generate(system: String, user: String, maxTokens: Int, timeout: Duration)
        async throws -> DigestGeneration
    {
        let worker = try await runningWorker()
        let reply = try await exchange(
            .generate(system: system, user: user, maxTokens: maxTokens),
            with: worker,
            timeout: timeout
        )
        guard let generation = reply.generation else {
            throw DigestWorkerError.failed(reply.error ?? "no text in the reply")
        }
        return generation
    }

    public func stop() {
        worker?.stop()
        worker = nil
    }

    private func runningWorker() async throws -> WorkerProcess {
        if let worker {
            return worker
        }
        let fresh: WorkerProcess
        do {
            fresh = try WorkerProcess(launch: launch)
        } catch {
            throw DigestWorkerError.cannotStart(String(describing: error))
        }
        worker = fresh
        let reply = try await exchange(.prepare, with: fresh, timeout: launch.prepareTimeout)
        guard reply.ready == true else {
            drop(fresh)
            throw DigestWorkerError.failed(reply.error ?? "the worker did not get ready")
        }
        return fresh
    }

    private func exchange(
        _ request: DigestWorkerRequest,
        with worker: WorkerProcess,
        timeout: Duration
    ) async throws -> DigestWorkerReply {
        let line: String
        do {
            line = try await worker.exchange(DigestWorkerLine.encode(request), timeout: timeout)
        } catch {
            drop(worker)
            throw DigestWorkerError(error)
        }
        guard let reply = try? DigestWorkerLine.decode(DigestWorkerReply.self, from: line) else {
            drop(worker)
            throw DigestWorkerError.badReply(line)
        }
        return reply
    }

    private func drop(_ stale: WorkerProcess) {
        stale.stop()
        if worker === stale {
            worker = nil
        }
    }
}
