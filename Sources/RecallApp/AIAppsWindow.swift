import AppKit
import RecallKit
import SwiftUI

@MainActor
final class AIAppsWindow: NSObject, NSWindowDelegate {
    private let model: AIAppsModel
    private let visual: VisualAccessModel?
    private var opened = false
    private lazy var window: NSWindow = {
        let view = AIAppsView(model: model, visual: visual)
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "AI Apps"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        return window
    }()

    init(dataDirectory: URL, visual: VisualAccessModel? = nil) {
        let setup = AIAppSetup(
            recall: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/recall"),
            dataDirectory: dataDirectory
        )
        model = AIAppsModel(setup: setup)
        self.visual = visual
    }

    func show() {
        opened = true
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        visual?.refresh()
        Task { await model.detect() }
    }

    func close() {
        guard opened else { return }
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        model.cancel()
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
            "At the last check, Recall verified a session started within the previous five minutes."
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
        case .connected: "Connected"
        case .unmanaged: "Managed manually"
        case .conflict: "Conflict"
        case .unavailable: "Unavailable"
        }
    }
}

extension AIAppsModel {
    func guidance(for app: AIApp) -> String? {
        guard let state = states[app] else { return nil }
        if let failure = failures[app] { return failure }
        if removed.contains(app) && state == .available {
            return "Entry removed. \(app.stopAccess)"
        }
        return app.guidance(for: state)
    }
}

private struct AIAppsView: View {
    let model: AIAppsModel
    let visual: VisualAccessModel?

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
                }
                Spacer(minLength: 0)
                HStack {
                    if model.busy {
                        ProgressView("Updating…").controlSize(.small)
                    }
                }
            }
        }
        .padding(22)
        .frame(width: 540, height: visual == nil ? 452 : 720, alignment: .topLeading)
    }

    private func row(_ app: AIApp) -> some View {
        GroupBox {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(app.displayName).font(.headline)
                        if let state = model.states[app] {
                            if state == .connected {
                                Label(state.label, systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            } else {
                                Text(state.label).foregroundStyle(.secondary)
                            }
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
            Button(change.title) { Task { await model.confirm() } }
                .buttonStyle(.borderedProminent)
        }
    }
}
