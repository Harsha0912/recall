import Foundation
import RecallDigest
import RecallEmbeddings

public protocol DigestGenerating: Sendable {
    func generate(_ prompt: DigestPrompt) async throws -> DigestGeneration
    func stop() async
}

public actor WorkerDigestGenerator: DigestGenerating {
    public static let workerName = "recall-digest-worker"

    public let executable: URL
    public let modelFile: URL
    public let contextTokens: Int
    public let timeout: Duration
    private var worker: WorkerProcess?
    private var stopped = false
    public private(set) var launches = 0

    public init(
        executable: URL,
        modelFile: URL,
        contextTokens: Int,
        timeout: Duration = .seconds(20 * 60)
    ) {
        self.executable = executable
        self.modelFile = modelFile
        self.contextTokens = contextTokens
        self.timeout = timeout
    }

    public static func workerBeside(_ executable: URL? = Bundle.main.executableURL) -> URL? {
        guard let executable else { return nil }
        let candidate = executable.resolvingSymlinksInPath()
            .deletingLastPathComponent()
            .appendingPathComponent(workerName)
        return FileManager.default.isExecutableFile(atPath: candidate.path) ? candidate : nil
    }

    public var workerProcessIdentifier: Int32? { worker?.processIdentifier }

    public func generate(_ prompt: DigestPrompt) async throws -> DigestGeneration {
        guard !stopped else { throw DigestFailure.stopped }
        let process = try running()
        let line: String
        do {
            line = try await process.exchange(DigestWorkerLine.encode(prompt), timeout: timeout)
        } catch {
            drop(process)
            throw stopped ? DigestFailure.stopped : DigestFailure.worker(Self.plain(error))
        }
        guard let reply = try? DigestWorkerLine.decode(DigestWorkerReply.self, from: line) else {
            drop(process)
            throw DigestFailure.worker("it sent something unreadable")
        }
        guard let generation = reply.generation else {
            throw DigestFailure.worker(reply.error ?? "it sent no answer")
        }
        return generation
    }

    public func stop() async {
        stopped = true
        guard let worker else { return }
        self.worker = nil
        worker.stop()
        await worker.exited()
    }

    private func running() throws -> WorkerProcess {
        if let worker {
            return worker
        }
        let environment = ProcessInfo.processInfo.environment.filter {
            ["HOME", "TMPDIR"].contains($0.key)
        }
        do {
            let fresh = try WorkerProcess(
                executable: executable,
                arguments: ["--model", modelFile.path, "--context", String(contextTokens)],
                environment: environment,
                qualityOfService: .background
            )
            worker = fresh
            launches += 1
            return fresh
        } catch {
            throw DigestFailure.worker("it could not start: \(error.localizedDescription)")
        }
    }

    private func drop(_ stale: WorkerProcess) {
        stale.stop()
        if worker === stale {
            worker = nil
        }
    }

    static func plain(_ error: any Error) -> String {
        switch error as? EmbeddingWorkerError {
        case .crashed(let signal): "it crashed (\(EmbeddingWorkerError.signalName(signal)))"
        case .exited(let status): "it quit with status \(status)"
        case .timedOut(let seconds): "it gave no answer in \(seconds / 60) minutes"
        default: String(describing: error)
        }
    }
}
