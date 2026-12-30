import AppKit
import RecallKit
import SwiftUI

@MainActor
final class AIAppsWindow: NSObject, NSWindowDelegate {
    let model: AIAppsModel
    private let visual: VisualAccessModel?
    private let room = AIAppsRoom()
    private var opened = false
    private lazy var window: NSWindow = makeWindow(on: NSScreen.main)

    func makeWindow(on screen: NSScreen?) -> NSWindow {
        fit(to: screen?.visibleFrame)
        let view = AIAppsView(model: model, visual: visual, room: room)
        let window = AIAppsPanel(contentViewController: NSHostingController(rootView: view))
        window.title = "AI Apps"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        return window
    }

    @objc private func screensChanged() {
        fit(to: (window.screen ?? NSScreen.main)?.visibleFrame)
    }

    func fit(to visible: NSRect?) {
        guard let visible else { return }
        let height = OnboardingWindow.contentHeight(in: visible)
        if room.height != height { room.height = height }
    }

    func windowDidChangeScreen(_ notification: Notification) {
        fit(to: (notification.object as? NSWindow)?.screen?.visibleFrame)
    }

    func windowDidResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
            let visible = window.screen?.visibleFrame
        else { return }
        let origin = OnboardingWindow.origin(for: window.frame, in: visible)
        if origin != window.frame.origin { window.setFrameOrigin(origin) }
    }

    init(dataDirectory: URL, visual: VisualAccessModel? = nil, model: AIAppsModel? = nil) {
        self.model =
            model
            ?? AIAppsModel(
                setup: AIAppSetup(
                    recall: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/recall"),
                    dataDirectory: dataDirectory
                )
            )
        self.visual = visual
    }

    func show() {
        opened = true
        fit(to: (window.screen ?? NSScreen.main)?.visibleFrame)
        AskedWindow.show(window)
        visual?.open()
        Task { await model.detect() }
    }

    func close() {
        guard opened else { return }
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        model.windowClosed()
        visual?.hide()
    }
}

extension AIApp {
    var displayName: String {
        switch self {
        case .claudeDesktop: "Claude Desktop"
        case .codex: "Codex"
        }
    }

    var restart: String {
        switch self {
        case .claudeDesktop: "Quit and reopen Claude Desktop."
        case .codex: "Start a new Codex CLI session."
        }
    }

    var stopAccess: String {
        switch self {
        case .claudeDesktop: "Quit Claude Desktop to end existing access."
        case .codex: "Close existing Codex CLI sessions to end their access."
        }
    }

    var mayHaveAccess: String { "\(displayName) may still have access." }

    func guidance(for state: AIAppState) -> String {
        switch state {
        case .notInstalled:
            switch self {
            case .claudeDesktop: "Install Claude Desktop in Applications, then check again."
            case .codex:
                "Install the Codex CLI in a Homebrew bin folder or ~/.local/bin, then reopen AI Apps."
            }
        case .detected:
            switch self {
            case .claudeDesktop: "Check Claude Desktop’s local MCP settings."
            case .codex: "Check runs the Codex CLI to inspect local MCP settings."
            }
        case .available:
            switch self {
            case .claudeDesktop: "Ready to connect on this Mac."
            case .codex: "Connect across projects for your Codex user."
            }
        case .registered:
            "No recent verification. Access may still be active. \(restart) Approve if prompted, then click Check within five minutes."
        case .connected:
            "Check verified a recent session only. To test an answer, go to \(FirstSearchCheck.location)."
        case .unmanaged:
            "You manage this Recall entry in \(displayName). Recall will leave it in place."
        case .conflict:
            "Another setting uses the Recall name. Review it in \(displayName)."
        case .unavailable:
            "Recall couldn’t verify the settings. Review access, then choose Check."
        }
    }
}

extension AIAppState {
    var label: String {
        switch self {
        case .notInstalled: "Not found"
        case .detected: "Detected"
        case .available: "Available"
        case .registered: "Configured"
        case .connected: "Recent session"
        case .unmanaged: "Managed manually"
        case .conflict: "Conflict"
        case .unavailable: "Unavailable"
        }
    }
}

extension AIAppsModel {
    func guidance(for app: AIApp) -> String? {
        guard let state = states[app] else { return nil }
        let slow = slowChecks.contains(app) ? AISetupError.slow.errorDescription : nil
        let notes = [slow, failures[app]].compactMap { $0 }
        if !notes.isEmpty { return notes.joined(separator: " ") }
        if removed.contains(app) && state == .available {
            return "Entry removed. \(app.stopAccess)"
        }
        return app.guidance(for: state)
    }
}

@MainActor
@Observable
final class AIAppsRoom {
    var height = CGFloat.infinity
}

final class AIAppsPanel: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        let flags = event.modifierFlags.intersection([.control, .command, .option, .shift])
        guard flags == .command, event.charactersIgnoringModifiers?.lowercased() == "w" else {
            return false
        }
        if !event.isARepeat { close() }
        return true
    }
}

struct AIAppsView: View {
    let model: AIAppsModel
    let visual: VisualAccessModel?
    let room: AIAppsRoom

    static func height(images: Bool, room: CGFloat) -> CGFloat { min(images ? 720 : 452, room) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Access to Recall history", systemImage: "lock.shield")
                .font(.title2.bold())
            Text(
                "Apps with access can search your history and send results, including screen text, web searches and transcripts, to their model providers."
            )
            if let change = model.pending {
                confirmation(change)
            } else {
                ForEach(AIApp.allCases, id: \.self) { app in
                    row(app)
                }
                if let visual {
                    ScrollView { VisualAccessSection(model: visual) }
                } else {
                    Spacer(minLength: 0)
                }
                HStack {
                    if model.busy {
                        ProgressView("Updating…").controlSize(.small)
                    }
                    if model.canCancel {
                        Button("Cancel") { model.cancel() }.keyboardShortcut(.cancelAction)
                    }
                }
            }
        }
        .padding(22)
        .frame(
            width: 540,
            height: Self.height(images: visual != nil, room: room.height),
            alignment: .topLeading
        )
    }

    private func row(_ app: AIApp) -> some View {
        GroupBox {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(app.displayName).font(.headline)
                        if let state = model.states[app] {
                            Text(state.label).foregroundStyle(.secondary)
                        }
                    }
                    if let guidance = model.guidance(for: app) {
                        Text(guidance)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 8) {
                    if let change = model.change(for: app) {
                        Button(change.title + "…") { model.request(app) }
                            .accessibilityLabel("\(change.title) \(app.displayName)")
                    }
                    Button("Check") {
                        Task { await model.check(app) }
                    }
                    .accessibilityLabel("Check \(app.displayName)")
                }
                .disabled(model.busy)
            }
            .padding(8)
            .frame(minHeight: 74)
        }
    }

    @ViewBuilder
    private func confirmation(_ change: AIAppChange) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Text("\(change.title) \(change.app.displayName)?").font(.headline)
                switch change {
                case .connect:
                    Text("Recall will add a local MCP server to \(change.app.displayName).")
                    if change.app == .codex {
                        Text("This applies across projects for your Codex user.")
                    }
                    Text("\(change.app.restart) Approve Recall if prompted.")
                case .disconnect:
                    Text(
                        "Recall will remove only the entry it added. \(change.app.stopAccess) Previously shared results may remain with the provider."
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
        Spacer(minLength: 0)
        HStack {
            Spacer()
            Button("Cancel") { model.cancel() }.keyboardShortcut(.cancelAction)
            Button(change.title) {
                guard let change = model.takeConfirmed() else { return }
                Task { await model.carryOut(change) }
            }
            .buttonStyle(.borderedProminent)
        }
    }
}
