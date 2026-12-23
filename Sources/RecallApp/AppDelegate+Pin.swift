import AppKit
import RecallKit
import RecallScreen

extension AppDelegate {
    func pinFrontWindow() {
        guard let context else { return }
        let config = context.config
        let exclusions = context.exclusions
        let pins = context.database.pins
        Task {
            do {
                let pinned = try await Task.detached { () throws -> Bool in
                    let reader = AccessibilityReader(
                        live: exclusions,
                        detection: BrowserDetection(config: config)
                    )
                    guard let window = try reader.frontWindow(),
                        let pin = FrontWindowPin.pin(for: window, exclusions: exclusions.current)
                    else { return false }
                    try pins.insert(pin)
                    return true
                }.value
                if pinned { statusItem.flash() }
                logger.log("pin front window: \(pinned ? "saved" : "skipped", privacy: .public)")
            } catch {
                logger.error("pin front window: \(String(describing: error), privacy: .public)")
            }
        }
    }
}
