import Foundation
import RecallCore
import RecallEmbeddings
import RecallStorage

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

    public static let maximumDownloadFailures = 5
    public static let spaceMargin: Int64 = 2_000_000_000

    public var modelReady: Bool { model.isDownloaded(in: folder) }

    public var plainFolder: URL? { settings.plainTextFolderURL() }

    public func digestFolder(dataDirectory: URL, files: LazyMediaFiles?) -> DigestFolder {
        var destination = DigestFolder(
            dataDirectory: dataDirectory,
            files: files,
            plainFolder: plainFolder
        )
        destination.requiresEnabledSetting = true
        return destination
    }

    public static func downloadWait(after failures: Int) -> TimeInterval {
        min(24, pow(2, Double(max(0, failures - 1)))) * 60 * 60
    }

    public func mayDownload(state: DigestState, now: Date) -> Bool {
        guard state.downloadFailures < Self.maximumDownloadFailures else { return false }
        guard let failed = state.downloadFailedAt else { return true }
        return now.timeIntervalSince(failed) >= Self.downloadWait(after: state.downloadFailures)
    }

    public func checkSpace(free: Int64? = nil) throws {
        let needed = Int64(model.downloadBytes) + Self.spaceMargin
        var probe = folder.root
        while !FileManager.default.fileExists(atPath: probe.path), probe.path != "/" {
            probe = probe.deletingLastPathComponent()
        }
        let available =
            free
            ?? (try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        guard available >= needed else {
            throw DigestFailure.notEnoughSpace(needed: needed, free: available)
        }
    }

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

    public func statusLine(state result: Result<DigestState, any Error>) -> String {
        if case .off(let reason) = decide(callMode: false, batteryLow: false, busy: false) {
            return reason
        }
        let state: DigestState
        switch result {
        case .success(let read): state = read
        case .failure(let error): return "on, but \(error)"
        }
        var parts: [String] = []
        if !modelReady {
            if state.downloadFailures >= Self.maximumDownloadFailures {
                parts.append(
                    "on, the model download failed \(state.downloadFailures) times and is not "
                        + "tried again on its own. Run `recall digest` to try once more"
                )
            } else {
                let percent = state.downloadFraction.map { ", \(Int($0 * 100))% done" } ?? ""
                parts.append("on, waiting for the model download (\(model.gigabytes)\(percent))")
            }
        } else if let day = state.lastWrittenDay {
            parts.append("on, last written for \(day), from \(settings.resolvedHour):00 each day")
        } else {
            parts.append("on, nothing written yet, from \(settings.resolvedHour):00 each day")
        }
        if let failure = state.lastFailure {
            let day = failure.day.map { " for \($0)" } ?? ""
            parts.append("last failure\(day): \(failure.message)")
        }
        if let folder = plainFolder {
            parts.append("plain text copies in \(folder.path)")
        }
        return parts.joined(separator: "; ")
    }
}
