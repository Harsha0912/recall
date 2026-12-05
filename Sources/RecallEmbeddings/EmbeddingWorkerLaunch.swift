import Foundation
import RecallCore

public struct EmbeddingWorkerLaunch: Equatable, Sendable {
    public static let passedThroughEnvironment = ["HOME", "TMPDIR", "RECALL_MODELS_DIR"]

    public var executable: URL
    public var arguments: [String]
    public var environment: [String: String]
    public var prepareTimeout: Duration
    public var requestTimeout: Duration

    public init(
        executable: URL,
        arguments: [String] = [],
        environment: [String: String] = [:],
        prepareTimeout: Duration = .seconds(30 * 60),
        requestTimeout: Duration = .seconds(120)
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.prepareTimeout = prepareTimeout
        self.requestTimeout = requestTimeout
    }

    public static func recallIndexWorker(
        executable: URL,
        tier: HardwareTier,
        parentEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> EmbeddingWorkerLaunch {
        EmbeddingWorkerLaunch(
            executable: executable,
            arguments: ["index", "worker", "--tier", tier.rawValue],
            environment: parentEnvironment.filter { passedThroughEnvironment.contains($0.key) }
        )
    }

    public static func recallBeside(
        _ currentExecutable: URL? = Bundle.main.executableURL
    ) -> URL? {
        guard let currentExecutable else { return nil }
        let candidate = currentExecutable.resolvingSymlinksInPath()
            .deletingLastPathComponent()
            .appendingPathComponent("recall")
        return FileManager.default.isExecutableFile(atPath: candidate.path) ? candidate : nil
    }
}
