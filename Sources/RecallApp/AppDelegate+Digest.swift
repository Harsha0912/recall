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
    var job: (runGuard: DigestRunGuard, generator: any DigestGenerating)?
    var download: Task<Void, Never>?
    let battery = BatteryCheck.below(DigestPolicy.batteryThreshold)
}

extension AppDelegate {
    func runDigestIfDue(now: Date = Date()) {
        guard let context, let databaseWatch else { return }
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
                setup.settings.isEnabled
                && (read.lastFailure.map {
                    now.timeIntervalSince($0.at) < DigestRunState.failureShownFor
                } ?? false)
        case .failure:
            failed = setup.settings.isEnabled
        }
        if failed != controller.state.digestFailed {
            controller.update { $0.digestFailed = failed }
        }
        let callMode =
            controller.state.control.callMode || (try? controller.control.read().callMode) != false
        if callMode {
            requestDigestStop(because: "call mode is on or recording control is unreadable")
        }
        let decision = setup.decide(
            callMode: callMode,
            batteryLow: digest.battery.shouldWait,
            busy: isRetentionRunning || context.database.hasPendingPurge
        )
        if case .off = decision {
            digest.download?.cancel()
            requestDigestStop(because: "the digest was turned off")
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
            startDigest(setup, context: context, database: databaseWatch, now: now)
        }
    }

    func digestCallModeChanged(_ callMode: Bool) {
        guard callMode else { return }
        requestDigestStop(because: "call mode turned on")
    }

    func stopDigest(because reason: String) async {
        await requestDigestStop(because: reason)?.value
    }

    @discardableResult
    func requestDigestStop(because reason: String) -> Task<Void, Never>? {
        guard let job = digest.job else { return nil }
        job.runGuard.stop()
        logger.log("digest: \(reason, privacy: .public), stopping the model process")
        return Task { await job.generator.stop() }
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
                    $0.downloadSucceeded()
                }
                logger.log("digest: model downloaded")
                digest.checkedAt = nil
            } catch DigestFailure.downloadBusy {
                return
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

    private func startDigest(
        _ setup: DigestSetup,
        context: CaptureContext,
        database: DatabaseFileWatch,
        now: Date
    ) {
        guard let generator = setup.generator() else { return }
        let runGuard = DigestRunGuard(database: database, control: controller.control)
        let job = DigestJob(
            dataDirectory: dataDirectory,
            database: context.database,
            folder: setup.digestFolder(dataDirectory: dataDirectory, files: context.mediaFiles),
            generator: generator,
            schedule: DigestSchedule(hour: setup.settings.resolvedHour),
            shouldStop: { runGuard.shouldStop() }
        )
        guard let due = try? job.dueDays(now: now), !due.isEmpty else { return }
        digest.job = (runGuard, generator)
        logger.log("digest: writing \(due.joined(separator: ", "), privacy: .public)")
        Task {
            let report = await Task.detached(priority: .background) {
                await job.run(now: now)
            }.value
            logger.log("digest: \(report.summary, privacy: .public)")
            digest.job = nil
            digest.checkedAt = nil
        }
    }
}
