import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallStorage
import os

struct DigestRunState {
    static let checkInterval: TimeInterval = 60
    static let downloadRetry: TimeInterval = 60 * 60
    static let failureShownFor: TimeInterval = 2 * 24 * 60 * 60

    var checkedAt: Date?
    var isRunning = false
    var downloadFailedAt: Date?
    var generator: (any DigestGenerating)?
    let stop = OSAllocatedUnfairLock(initialState: false)
    let battery = BatteryCheck.below(DigestPolicy.batteryThreshold)
}

extension AppDelegate {
    func runDigestIfDue(now: Date = Date()) {
        guard let context, !digest.isRunning else { return }
        if let last = digest.checkedAt, now.timeIntervalSince(last) < DigestRunState.checkInterval {
            return
        }
        digest.checkedAt = now
        guard let config = try? ConfigFile.load(dataDirectory: dataDirectory) else { return }
        let setup = DigestSetup(settings: config.digest, tier: context.tier)
        let state = (try? DigestStateFile.read(in: dataDirectory)) ?? DigestState()
        let failed = state.lastFailure.map {
            now.timeIntervalSince($0.at) < DigestRunState.failureShownFor
        }
        if (failed ?? false) != controller.state.digestFailed {
            controller.update { $0.digestFailed = failed ?? false }
        }
        let decision = setup.decide(
            callMode: controller.state.control.callMode,
            batteryLow: digest.battery.shouldWait,
            busy: isRetentionRunning || context.database.hasPendingPurge
        )
        switch decision {
        case .off, .wait:
            return
        case .download:
            downloadDigestModel(setup, now: now)
        case .run:
            startDigest(setup, database: context.database, now: now)
        }
    }

    func digestCallModeChanged(_ callMode: Bool) {
        guard callMode, digest.isRunning, let generator = digest.generator else { return }
        digest.stop.withLock { $0 = true }
        logger.log("digest: call mode turned on, stopping the model process")
        Task { await generator.stop() }
    }

    private func downloadDigestModel(_ setup: DigestSetup, now: Date) {
        if let failed = digest.downloadFailedAt,
            now.timeIntervalSince(failed) < DigestRunState.downloadRetry
        {
            return
        }
        digest.isRunning = true
        let directory = dataDirectory
        let lastPercent = OSAllocatedUnfairLock(initialState: -1)
        let folder = ModelFolder(
            root: setup.folder.root,
            fetch: ProgressFetch.fetch { fraction in
                let percent = Int(fraction * 100)
                let changed = lastPercent.withLock { last in
                    defer { last = percent }
                    return last != percent
                }
                guard changed else { return }
                _ = try? DigestStateFile.update(in: directory) { $0.downloadFraction = fraction }
            }
        )
        let model = setup.model
        logger.log("digest: downloading \(model.repository, privacy: .public)")
        Task {
            defer { digest.isRunning = false }
            do {
                try await Task.detached(priority: .utility) {
                    try await model.download(into: folder)
                }.value
                _ = try? DigestStateFile.update(in: directory) { $0.downloadFraction = nil }
                logger.log("digest: model downloaded")
                digest.downloadFailedAt = nil
                digest.checkedAt = nil
            } catch {
                logger.error(
                    "digest: download failed: \(String(describing: error), privacy: .public)"
                )
                digest.downloadFailedAt = Date()
                _ = try? DigestStateFile.update(in: directory) {
                    $0.downloadFraction = nil
                    $0.failed(
                        day: nil,
                        message: "the model download failed: \(error)",
                        at: Date()
                    )
                }
            }
        }
    }

    private func startDigest(_ setup: DigestSetup, database: RecallDatabase, now: Date) {
        guard let generator = setup.generator() else { return }
        let stop = digest.stop
        stop.withLock { $0 = false }
        let job = DigestJob(
            dataDirectory: dataDirectory,
            database: database,
            generator: generator,
            schedule: DigestSchedule(hour: setup.settings.resolvedHour),
            shouldStop: { stop.withLock { $0 } }
        )
        guard !job.dueDays(now: now).isEmpty else { return }
        digest.isRunning = true
        digest.generator = generator
        logger.log(
            "digest: writing \(job.dueDays(now: now).joined(separator: ", "), privacy: .public)"
        )
        Task {
            let report = await Task.detached(priority: .background) {
                await job.run(now: now)
            }.value
            logger.log("digest: \(report.summary, privacy: .public)")
            digest.isRunning = false
            digest.generator = nil
            digest.checkedAt = nil
        }
    }
}
