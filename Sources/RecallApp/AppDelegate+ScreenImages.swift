import AppKit
import RecallKit
import RecallServer

extension AppDelegate {
    static let screenImageOrigin: (any VisualOrigin)? = VisualCoverageOrigin()
    static let screenImageRelayShipped = false
    static var screenImagesOffered: Bool { screenImageOrigin != nil && screenImageRelayShipped }

    static func screenImagesWanted(saved: Bool, offered: Bool = screenImagesOffered) -> Bool {
        offered && saved
    }

    static func launchChoice(
        _ choice: ScreenImagesChoice,
        offered: Bool = screenImagesOffered
    ) -> Bool {
        let saved = choice.isOn
        if saved && !offered { try? choice.save(false) }
        return screenImagesWanted(saved: saved, offered: offered)
    }

    func screenImagesMaker() -> VisualSharingService.Make {
        VisualSharingService.assembled(
            dataDirectory: dataDirectory,
            recall: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/recall"),
            queries: { [weak self] in self?.screenImageQueries() },
            origin: Self.screenImageOrigin,
            relayShipped: Self.screenImageRelayShipped,
            pairingChanged: { [weak self] in
                Task { @MainActor in self?.screenImagePairingChanged() }
            },
            endSession: { [weak self] in self?.visualSharing.endSession($0) }
        )
    }

    func setScreenImages(_ shared: Bool) {
        guard Self.screenImagesWanted(saved: shared) || !shared else { return }
        visualSharing.sessionChanged(locked: awayGate.isAway || controller.state.isAsleep)
        visualSharing.switchTo(shared) { [dataDirectory] in
            try ScreenImagesChoice(dataDirectory: dataDirectory).save($0)
        }
        screenImagesChanged()
    }

    func applyScreenImages(_ shared: Bool) {
        visualSharing.sessionChanged(locked: awayGate.isAway || controller.state.isAsleep)
        visualSharing.apply(enabled: Self.screenImagesWanted(saved: shared))
        screenImagesChanged()
    }

    func stopScreenImages() {
        visualSharing.quit()
        screenImagesChanged()
    }

    private func screenImagesChanged() {
        controller.update {
            $0.screenImagesOffered = Self.screenImagesOffered
            $0.screenImages = visualSharing.state
        }
        if visualAIApps?.access !== visualSharing.access {
            visualAIApps?.window.close()
            visualAIApps = nil
            knownPairings = []
            announcedPairings = []
        }
    }

    func showAIApps() {
        guard let access = visualSharing.access else {
            aiApps.show()
            return
        }
        let window =
            visualAIApps.flatMap { $0.access === access ? $0.window : nil }
            ?? AIAppsWindow(dataDirectory: dataDirectory, visual: access)
        visualAIApps = (window, access)
        window.show()
    }

    private func screenImageQueries() -> RecallQueries? {
        guard let context else { return nil }
        let database = context.database.hiding(context.config.claudeHidden)
        return RecallQueries(
            database: database,
            searcher: ServiceSearch(database: database, engine: nil),
            control: controller.control,
            dataDirectory: context.dataDirectory,
            mediaFiles: context.mediaFiles
        )
    }

    private func screenImagePairingChanged() {
        guard let access = visualSharing.access else { return }
        access.refresh()
        let current = Set(access.sessions.filter { !$0.isWaiting }.map(\.id))
        let vanished = knownPairings.subtracting(current)
        knownPairings = current
        vanished.forEach(visualSharing.endSession)
        let waiting = access.sessions.filter(\.isWaiting)
        announcedPairings.formIntersection(waiting.map(\.id))
        guard let waiting = waiting.first(where: { !announcedPairings.contains($0.id) }) else {
            return
        }
        announcedPairings.insert(waiting.id)
        showAIApps()
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement:
                    "A \(waiting.kind.displayName) session is waiting. "
                    + "Type the pairing code shown in its chat into Recall.",
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
    }
}

extension VisualSession {
    var isWaiting: Bool {
        if case .pending = state { return true }
        return false
    }
}
