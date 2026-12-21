import AppKit
import SwiftUI

struct RemoteSetupConnection {
    var pairingID = UUID()
    var legacy = false
    let host: String
    let verifiedHost: String?
    let images: Bool
    let fullImages: Bool

    var verified: Bool { verifiedHost == host }

    var waitingLine: String {
        images
            ? "Route ready. Waiting for the first client handshake."
            : "Route ready. Clients with the current authorization can connect."
    }
}

@MainActor
protocol RemoteSetupModel: AnyObject {
    var connection: RemoteSetupConnection? { get }
    var proposed: String? { get }
    var status: String { get }
    var checking: Bool { get }
    var suspended: Bool { get }
    var imagesEnabled: Bool { get }
    var stopping: Bool { get }
    var invalid: Bool { get }
    var quitBlocked: Bool { get }
    var lastHandshake: Date? { get }
    var urlStatus: String { get }
    var copyStatus: String { get }
    func setupClosed()
    func setupFocused()
    @discardableResult func checkRoute() -> Task<Void, Never>?
    func pair(images: Bool, full: Bool)
    func copyURL(_ expected: FunnelServer)
    func copyAuthorization(for pairingID: UUID)
    func stop()
    func retry()
}

extension RemoteSetupModel {
    var server: FunnelServer? {
        guard !suspended, !invalid, !stopping, !checking, !quitBlocked else { return nil }
        if let connection {
            guard connection.verified else { return nil }
            return FunnelServer(connection.host)
        }
        return proposed.flatMap(FunnelServer.init)
    }

    func makePanel() -> NSWindow {
        let frame = RemoteSetupWindow(
            contentRect: NSRect(origin: .zero, size: RemoteAccessView.size),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        )
        frame.isReleasedWhenClosed = false
        frame.title = "Remote MCP"
        frame.sharingType = .readOnly
        frame.access = self
        frame.contentView = NSHostingView(rootView: RemoteAccessView(access: self))
        return frame
    }
}

private final class RemoteSetupWindow: NSWindow {
    weak var access: (any RemoteSetupModel)?

    override func close() {
        access?.setupClosed()
        super.close()
    }

    override func becomeKey() {
        super.becomeKey()
        access?.setupFocused()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown,
            event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
            event.charactersIgnoringModifiers?.lowercased() == "c",
            let access, let server = access.server
        else { return super.performKeyEquivalent(with: event) }
        if !event.isARepeat { access.copyURL(server) }
        return true
    }
}

struct RemoteAccessView: View {
    static let size = NSSize(width: 540, height: 570)
    let access: any RemoteSetupModel
    @State private var images = false
    @State private var full = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Personal remote access").font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            if let server = access.server {
                address(server)
            } else if !access.suspended || access.quitBlocked || access.invalid
                || access.connection?.verified == false
            {
                Text(access.status)
            }
            if access.suspended && !access.quitBlocked {
                Text(
                    "Access paused. Resume recording and unlock this Mac. If Recall cannot confirm the session, lock and unlock once while Recall is running."
                )
            }
            if access.quitBlocked {
                Text("Keep Recall open until cleanup succeeds.")
            } else if let connection = access.connection {
                if let last = access.lastHandshake {
                    Text("Last authenticated setup \(last.formatted())").font(.callout)
                } else if access.server != nil {
                    Text(connection.waitingLine).font(.callout)
                }
                Text(
                    connection.images
                        ? (connection.fullImages
                            ? "Full saved images" : "Review each image request") : "Text only"
                )
                if connection.images && !access.imagesEnabled {
                    Text("Screen Images for AI Apps is off. Only text is available.")
                }
                if access.server != nil {
                    if connection.legacy {
                        Text(
                            "The original value can’t be recovered. Copy Authorization creates a new value for more clients. Existing clients keep working."
                        )
                    }
                    Button("Copy Authorization", systemImage: "doc.on.doc") {
                        access.copyAuthorization(for: connection.pairingID)
                    }
                    .accessibilityLabel("Copy Authorization")
                    .accessibilityValue(access.copyStatus)
                    if !access.copyStatus.isEmpty { Text(access.copyStatus).bold() }
                    Text(
                        "Use Streamable HTTP. Paste the URL first, then the Authorization header. You can copy it again from Keychain for each trusted client."
                    )
                }
                Text("All clients share the same access. Stop and Revoke disconnects them all.")
            } else if !access.invalid {
                Text(
                    "Open a public HTTPS endpoint with Tailscale Funnel. Anyone with the copied header can search all shared history, including screen text and speech transcripts, until you stop access here. This persists across launches."
                )
                Text(
                    "This Mac must stay online and awake. Recall hosts no cloud copy. Provider charges may apply."
                )
                .font(.callout)
                Toggle("Include eligible saved screen images", isOn: $images)
                    .disabled(!access.imagesEnabled)
                    .onChange(of: access.imagesEnabled) { _, enabled in
                        if !enabled { images = false; full = false }
                    }
                if !access.imagesEnabled {
                    Text("Enable Screen Images for AI Apps to include images.").font(.caption)
                }
                if images {
                    Toggle("Allow full images without asking each time", isOn: $full)
                    Text(
                        "Images can contain visible secrets. Text masking does not apply to pixels."
                    )
                    .font(.caption)
                }
                Text(
                    "Recall saves the authorization value in Keychain. Paste it only into a trusted client. Clipboard managers may retain it."
                )
                .font(.caption)
            }
            Spacer()
            HStack {
                if access.quitBlocked {
                    Button("Retry Quit") { NSApp.terminate(nil) }
                } else if access.connection != nil || access.invalid {
                    Button("Stop and Revoke", role: .destructive) { access.stop() }
                    if access.connection != nil { Button("Retry Connection") { access.retry() } }
                } else if access.proposed == nil {
                    Button(access.checking ? "Checking…" : "Check Tailscale") {
                        access.checkRoute()
                    }.disabled(access.suspended || access.checking)
                } else {
                    Button("Check Again") {
                        access.checkRoute()
                    }
                    Button("Start Personal Funnel") {
                        access.pair(images: images, full: images && full)
                        images = false
                        full = false
                    }.disabled(access.suspended || (images && !access.imagesEnabled))
                }
            }.disabled(access.stopping)
        }
        .padding(24)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func address(_ server: FunnelServer) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(access.connection == nil ? "Proposed URL" : "Server URL")
                    .font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("⌘C").font(.callout).foregroundStyle(.secondary).accessibilityHidden(true)
                Button("Copy URL", systemImage: "doc.on.doc") { access.copyURL(server) }
                    .accessibilityLabel("Copy URL")
                    .accessibilityValue(access.urlStatus)
                    .accessibilityHint("Press Command-C to copy the full server URL.")
                    .help("Copy the full server URL (⌘C)")
            }
            Text(verbatim: server.url)
                .font(.system(.body, design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("remote.server.url")
            if !access.urlStatus.isEmpty {
                Text(access.urlStatus).font(.callout.bold())
                    .fixedSize(horizontal: false, vertical: true)
            } else if access.connection == nil {
                Text("Use this address as the server URL. It goes live after you start the funnel.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }
}
