import AppKit

extension AppDelegate {
    func makeContextRangeController() -> ContextRangeController {
        let marker = ContextRangeController(
            input: ContextRangeMacInput(),
            availability: { [weak self] in
                guard let self else { return false }
                guard self.lifecycleCoordinator.confirmedSession,
                    self.controller.state.phase == .recording
                else { return false }
                return self.context != nil && self.sources != nil
                    && self.lifecycleCoordinator.running
                    && self.controller.state.isDatabaseOpen && !self.controller.state.control.paused
                    && !self.awayGate.isAway && !self.awayGate.stopsAudio
                    && !self.controller.state.isAway && !self.controller.state.isAsleep
            },
            copy: { command in
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                return pasteboard.setString(command, forType: .string)
            }
        )
        marker.onChange = { [weak self] in self?.statusItem.updateMarker($0) }
        marker.onCopied = { [weak self] in self?.statusItem.flash() }
        return marker
    }
}
