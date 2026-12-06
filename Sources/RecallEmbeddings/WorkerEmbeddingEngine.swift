import Foundation

public actor WorkerEmbeddingEngine: EmbeddingEngine {
    public nonisolated let modelID: String
    public nonisolated let dimensions: Int
    public nonisolated let maxCharacters: Int
    private let launch: EmbeddingWorkerLaunch
    private let turns = TurnLock()
    private var worker: WorkerProcess?

    public init(modelID: String, dimensions: Int, maxCharacters: Int, launch: EmbeddingWorkerLaunch)
    {
        self.modelID = modelID
        self.dimensions = dimensions
        self.maxCharacters = maxCharacters
        self.launch = launch
    }

    public init(model: EmbeddingModel, launch: EmbeddingWorkerLaunch) {
        self.init(
            modelID: model.id,
            dimensions: model.dimensions,
            maxCharacters: model.maxCharacters,
            launch: launch
        )
    }

    public var workerProcessIdentifier: Int32? { worker?.processIdentifier }

    public func prepare() async throws {
        try await turns.whileHeld { _ = try await self.runningWorker() }
    }

    public func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        try await turns.whileHeld { try await self.embedEach(texts, as: purpose) }
    }

    public func stop() {
        worker?.stop()
        worker = nil
    }

    private func embedEach(_ texts: [String], as purpose: EmbeddingPurpose) async throws
        -> [[Float]]
    {
        var vectors: [[Float]] = []
        for text in texts {
            let worker = try await runningWorker()
            let reply = try await exchange(
                .embed(text, as: purpose),
                with: worker,
                timeout: launch.requestTimeout
            )
            guard let vector = reply.vector else {
                throw EmbeddingWorkerError.failed(reply.error ?? "no vector in the reply")
            }
            vectors.append(vector)
        }
        return vectors
    }

    private func runningWorker() async throws -> WorkerProcess {
        if let worker {
            return worker
        }
        let fresh: WorkerProcess
        do {
            fresh = try WorkerProcess(launch: launch)
        } catch {
            throw EmbeddingWorkerError.cannotStart(String(describing: error))
        }
        worker = fresh
        let reply = try await exchange(.prepare, with: fresh, timeout: launch.prepareTimeout)
        guard reply.ready == true else {
            drop(fresh)
            throw EmbeddingWorkerError.failed(reply.error ?? "the worker did not get ready")
        }
        return fresh
    }

    private func exchange(
        _ request: EmbeddingWorkerRequest,
        with worker: WorkerProcess,
        timeout: Duration
    ) async throws -> EmbeddingWorkerReply {
        let line: String
        do {
            line = try await worker.exchange(EmbeddingWorkerLine.encode(request), timeout: timeout)
        } catch {
            drop(worker)
            throw error
        }
        guard let reply = try? EmbeddingWorkerLine.decode(EmbeddingWorkerReply.self, from: line)
        else {
            drop(worker)
            throw EmbeddingWorkerError.badReply(line)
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
