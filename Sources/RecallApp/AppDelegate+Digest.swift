import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallStorage
import os

struct DigestRunState {
    static let checkInterval: TimeInterval = 60
    static let failureShownFor: TimeInterval = 2 * 24 * 60 * 60

    var checkedAt: Date?
    var job: Task<Void, Never>?
    var download: Task<Void, Never>?
    var generator: (any DigestGenerating)?
    let stop = OSAllocatedUnfairLock(initialState: false)
    let battery = BatteryCheck.below(DigestPolicy.batteryThreshold)
}

extension AppDelegate {
    func runDigestIfDue(now: Date = Date()) {
        guard let context else { return }
        if let last = digest.checkedAt, now.timeIntervalSince(last) < DigestRunState.checkInterval {
            return
        }
        digest.checkedAt = now
        guard let config = try? ConfigFile.load(dataDirectory: dataDirectory) else { return }
        let setup = DigestSetup(settings: config.digest, tier: context.tier)
        let state = Result { try DigestStateFile.read(in: dataDirectory) }
        let failed: Bool
        switch state {
        case .success(let read):
            failed =
                read.lastFailure.map {
                    now.timeIntervalSince($0.at) < DigestRunState.failureShownFor
                } ?? false
        case .failure:
            failed = setup.settings.isEnabled
        }
        if failed != controller.state.digestFailed {
            controller.update { $0.digestFailed = failed }
        }
        let decision = setup.decide(
            callMode: controller.state.control.callMode,
            batteryLow: digest.battery.shouldWait,
            busy: isRetentionRunning || context.database.hasPendingPurge
        )
        if case .off = decision {
            digest.download?.cancel()
            Task { await stopDigest(because: "the digest was turned off") }
            return
        }
        guard digest.job == nil, digest.download == nil, case .success(let read) = state else {
            return
        }
        switch decision {
        case .off, .wait:
            return
        case .download:
            downloadDigestModel(setup, state: read, now: now)
        case .run:
            startDigest(setup, context: context, now: now)
        }
    }

    func digestCallModeChanged(_ callMode: Bool) {
        guard callMode else { return }
        Task { await stopDigest(because: "call mode turned on") }
    }

    func stopDigest(because reason: String) async {
        guard digest.job != nil, let generator = digest.generator else { return }
        digest.stop.withLock { $0 = true }
        logger.log("digest: \(reason, privacy: .public), stopping the model process")
        await generator.stop()
    }

    private func downloadDigestModel(_ setup: DigestSetup, state: DigestState, now: Date) {
        guard setup.mayDownload(state: state, now: now) else { return }
        let directory = dataDirectory
        do {
            try setup.checkSpace()
        } catch {
            _ = try? DigestStateFile.update(in: directory) {
                $0.failed(day: nil, message: "\(error)", at: now)
                $0.downloadFailures += 1
                $0.downloadFailedAt = now
            }
            return
        }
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
        digest.download = Task {
            defer { digest.download = nil }
            do {
                try await model.download(into: folder)
                _ = try? DigestStateFile.update(in: directory) {
                    $0.downloadFraction = nil
                    $0.downloadFailures = 0
                    $0.downloadFailedAt = nil
                }
                logger.log("digest: model downloaded")
                digest.checkedAt = nil
            } catch {
                let cancelled = Task.isCancelled
                logger.error(
                    "digest: download stopped: \(String(describing: error), privacy: .public)"
                )
                _ = try? DigestStateFile.update(in: directory) {
                    $0.downloadFraction = nil
                    guard !cancelled else { return }
                    $0.downloadFailures += 1
                    $0.downloadFailedAt = Date()
                    $0.failed(day: nil, message: "the model download failed: \(error)", at: Date())
                }
            }
        }
    }

    private func startDigest(_ setup: DigestSetup, context: CaptureContext, now: Date) {
        guard let generator = setup.generator() else { return }
        let stop = digest.stop
        stop.withLock { $0 = false }
        let job = DigestJob(
            dataDirectory: dataDirectory,
            database: context.database,
            folder: setup.digestFolder(dataDirectory: dataDirectory, files: context.mediaFiles),
            generator: generator,
            schedule: DigestSchedule(hour: setup.settings.resolvedHour),
            shouldStop: { stop.withLock { $0 } }
        )
        guard let due = try? job.dueDays(now: now), !due.isEmpty else { return }
        digest.generator = generator
        logger.log("digest: writing \(due.joined(separator: ", "), privacy: .public)")
        digest.job = Task {
            let report = await Task.detached(priority: .background) {
                await job.run(now: now)
            }.value
            logger.log("digest: \(report.summary, privacy: .public)")
            digest.job = nil
            digest.generator = nil
            digest.checkedAt = nil
        }
    }
}
