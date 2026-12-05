import Foundation
import RecallCore
import RecallKeychain

public enum TestHooks {
    public static let environmentKey = "RECALL_TEST_HOOKS"

    public static func refusal(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        dataDirectory: URL,
        defaultDirectory: URL = RecallConfig.defaultDataDirectory
    ) -> String? {
        guard environment[environmentKey] == "1" else {
            return "test hooks are off. Set \(environmentKey)=1 for both Recall.app and recall."
        }
        if canonical(dataDirectory) == canonical(defaultDirectory) {
            return "test hooks never run on the default data folder "
                + "\(defaultDirectory.path). Use a throwaway RECALL_DATA_DIR."
        }
        if KeychainKeyStore.service(from: environment) == KeychainKeyStore.standardService {
            return "test hooks never run on the default Keychain service. Set "
                + "\(KeychainKeyStore.environmentKey) to a throwaway name."
        }
        return nil
    }

    private static func canonical(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }
}

public struct SimulationSender: Sendable {
    public enum Outcome: Equatable, Sendable {
        case handled(LifecycleStatus)
        case refusedByApp(String)
        case appNotRunning
        case noAnswer
    }

    public let dataDirectory: URL

    public init(dataDirectory: URL) {
        self.dataDirectory = dataDirectory
    }

    public func send(
        _ event: SystemEvent,
        now: Date = Date(),
        timeout: TimeInterval = 15,
        isRunning: (Int32) -> Bool = AppStatus.processIsRunning
    ) throws -> Outcome {
        guard let status = try? AppStatusFile.read(in: dataDirectory),
            !status.isStale(now: now, isRunning: isRunning)
        else { return .appNotRunning }
        let control = RecordingControl(dataDirectory: dataDirectory)
        let saved = try control.update { state in
            state.simulation = SimulationRequest(
                event: event.rawValue,
                requestedAt: BufferDiscardRequest.requestTime(
                    now: now,
                    previous: state.simulation?.requestedAt
                )
            )
        }
        guard let request = saved.simulation else { return .noAnswer }
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let outcome = answer(to: request) {
                return outcome
            }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < deadline
        return .noAnswer
    }

    func answer(to request: SimulationRequest) -> Outcome? {
        guard let lifecycle = (try? AppStatusFile.read(in: dataDirectory))?.lifecycle,
            let handled = lifecycle.handledRequestAt, handled >= request.requestedAt
        else { return nil }
        if let refused = lifecycle.refusedRequest {
            return .refusedByApp(refused)
        }
        return .handled(lifecycle)
    }
}
