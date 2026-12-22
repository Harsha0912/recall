import AppKit
import RecallCore
import RecallKit

extension AppDelegate {
    func setNeverRecorded(_ entry: ExclusionEntry, on: Bool) {
        guard !awayGate.isAway, !controller.state.isAway, !controller.state.isAsleep else { return }
        let list = context?.exclusions
        list?.beginChange()
        do {
            let saved = try ConfigFile.setExclusion(entry, on: on, dataDirectory: dataDirectory)
            list?.replace(bundleIDs: saved.bundleIDs, hosts: saved.hosts)
        } catch {
            list?.endChange()
            logger.error("never recorded: \(String(describing: error), privacy: .private)")
            refreshNeverRecorded()
            ProblemAlert.show(
                "Recall could not save that change",
                message: "The list is the same as before. " + ProblemAlert.advice(for: error),
                details: "\(error)"
            )
            return
        }
        refreshNeverRecorded()
        guard let list else { return }
        let began = ContinuousClock.now
        let restart = lifecycleCoordinator.enqueue { [weak self] sources in
            let restarted = await sources.restartScreen { list.endChange() }
            let gap = ContinuousClock.now - began
            Task { @MainActor in self?.neverRecordedApplied(restarted, after: gap) }
        }
        if restart == nil { list.endChange() }
    }

    private func refreshNeverRecorded() {
        guard let settings = searchPanel.model?.settings, settings.section == .neverRecorded
        else { return }
        settings.refresh()
    }

    private func neverRecordedApplied(_ restarted: Bool, after gap: Duration) {
        refreshSourceLines()
        guard !restarted else {
            logger.log("never recorded: the new list was in use after \(gap, privacy: .public)")
            return
        }
        logger.error("never recorded: screen recording did not restart")
        ProblemAlert.show(
            "Screen recording didn’t restart",
            message:
                "Your list is saved. Recall isn’t recording your screen now, and starts again when the recorder answers. If that takes long, quit Recall and open it again. Sound isn’t affected.",
            details: "A screen recorder didn’t answer while the list of apps and websites changed."
        )
    }
}
