import Foundation
import RecallCore
import RecallEmbeddings

public struct DigestSetup: Sendable {
    public var settings: DigestSettings
    public var tier: HardwareTier
    public var model: DigestModel
    public var folder: ModelFolder
    public var worker: URL?

    public init(
        settings: DigestSettings,
        tier: HardwareTier,
        model: DigestModel = .standard,
        folder: ModelFolder = .standard(),
        worker: URL? = WorkerDigestGenerator.workerBeside()
    ) {
        self.settings = settings
        self.tier = tier
        self.model = model
        self.folder = folder
        self.worker = worker
    }

    public static func load(dataDirectory: URL) throws -> DigestSetup {
        let config = try ConfigFile.load(dataDirectory: dataDirectory)
        return DigestSetup(
            settings: config.digest,
            tier: config.transcriptionTier.resolved(for: HardwareTier.current())
        )
    }

    public var modelReady: Bool { model.isDownloaded(in: folder) }

    public func decide(callMode: Bool, batteryLow: Bool, busy: Bool) -> DigestDecision {
        DigestPolicy.decide(
            settings: settings,
            tier: tier,
            callMode: callMode,
            batteryLow: batteryLow,
            busy: busy,
            modelReady: modelReady,
            workerFound: worker != nil
        )
    }

    public func generator() -> (any DigestGenerating)? {
        guard let worker, modelReady else { return nil }
        return WorkerDigestGenerator(
            executable: worker,
            modelFile: model.fileURL(in: folder),
            contextTokens: model.contextTokens
        )
    }

    public func statusLine(state: DigestState) -> String {
        if case .off(let reason) = decide(callMode: false, batteryLow: false, busy: false) {
            return reason
        }
        var parts: [String] = []
        if !modelReady {
            let percent = state.downloadFraction.map { ", \(Int($0 * 100))% done" } ?? ""
            parts.append(
                "on, waiting for the model download (\(model.gigabytes)\(percent))"
            )
        } else if let day = state.lastWrittenDay {
            parts.append("on, last written for \(day), at \(settings.resolvedHour):00 each night")
        } else {
            parts.append("on, nothing written yet, runs at \(settings.resolvedHour):00 each night")
        }
        if let failure = state.lastFailure {
            let day = failure.day.map { " for \($0)" } ?? ""
            parts.append("last failure\(day): \(failure.message)")
        }
        return parts.joined(separator: "; ")
    }
}
