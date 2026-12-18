import AppKit
import Observation
import SwiftUI

@MainActor
final class VisualShareWindow: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var model: ShareApprovalModel?

    func present(_ model: ShareApprovalModel) {
        self.model = model
        let created = panel == nil
        let panel = panel ?? makePanel(model)
        self.panel = panel
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        if created { follow(model) }
    }

    func dismiss() {
        guard let panel else { return }
        self.panel = nil
        panel.delegate = nil
        panel.close()
    }

    func windowWillClose(_ notification: Notification) {
        panel = nil
        model?.cancel()
    }

    private func makePanel(_ model: ShareApprovalModel) -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 460),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = "Share Screen Images"
        panel.isReleasedWhenClosed = false
        panel.sharingType = .none
        panel.contentView = NSHostingView(rootView: ShareApprovalView(model: model))
        panel.delegate = self
        panel.center()
        return panel
    }

    private func follow(_ model: ShareApprovalModel) {
        withObservationTracking {
            _ = model.state
        } onChange: { [weak self, weak model] in
            Task { @MainActor in
                guard let self, let model, self.model === model, self.panel != nil else { return }
                if case .cancelled = model.state {
                    self.dismiss()
                } else {
                    self.follow(model)
                }
            }
        }
    }
}
