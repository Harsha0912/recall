import AppKit
import RecallKit
import RecallServer

extension AppDelegate {
    static let screenImageOrigin: (any VisualOrigin)? = VisualUnprovenOrigin()
    static let screenImageRelayShipped = true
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
            sessionsChanged: { [weak self] in
                Task { @MainActor in self?.visualSharing.access?.changed() }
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
        }
    }

    func showAIApps() {
        guard let access = visualSharing.access else {
            aiApps.show()
            return
        }
        let window =
            visualAIApps.flatMap { $0.access === access ? $0.window : nil }
            ?? AIAppsWindow(dataDirectory: dataDirectory, visual: access, model: aiApps.model)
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
}
