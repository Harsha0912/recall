import AppKit
import Observation
import RecallKit
import RecallServer
import SwiftUI
import os

struct RemoteGrant: Equatable, Codable, Sendable {
    let version: Int
    let host: String
    let pairing: RemotePairing
    let images: Bool

    static func file(in directory: URL) -> URL {
        directory.appendingPathComponent("personal-remote-mcp.json")
    }

    static func load(in directory: URL) -> Self? {
        let url = file(in: directory)
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            info.st_uid == getuid(), info.st_mode & 0o077 == 0, info.st_nlink == 1,
            info.st_size <= 1024, let bytes = try? Data(contentsOf: url),
            let grant = try? JSONDecoder().decode(Self.self, from: bytes),
            grant.version == 1, !grant.host.isEmpty, grant.images || !grant.pairing.fullImages
        else { return nil }
        return grant
    }

    func save(in directory: URL) throws {
        let staging = directory.appendingPathComponent(".remote-\(UUID())")
        defer { unlink(staging.path) }
        guard
            FileManager.default.createFile(
                atPath: staging.path,
                contents: try JSONEncoder().encode(self),
                attributes: [.posixPermissions: 0o600]
            ),
            link(staging.path, Self.file(in: directory).path) == 0
        else { throw CocoaError(.fileWriteUnknown) }
    }

    static func remove(in directory: URL) -> Bool {
        unlink(file(in: directory).path) == 0 || errno == ENOENT
    }
}

@MainActor
protocol RemoteRouting: AnyObject {
    var host: String? { get }
    func start(port: UInt16, changed: @escaping @MainActor (String) -> Void)
    func stop() async -> Bool
}

extension RemoteFunnel: RemoteRouting {}

@MainActor @Observable
final class RemoteAccess {
    private let directory: URL
    private let window = VisualShareWindow()
    private var coordinator: VisualShareCoordinator?
    private var endpoint: RemoteMCP?
    private var route: (any RemoteRouting)?
    private let makeRoute: @MainActor (String) -> any RemoteRouting
    private let proposedHost: @MainActor () async throws -> String
    private(set) var proposed: String?
    private(set) var checking = false
    private var quitting = false
    private var removalPending = false

    nonisolated static func permits(_ probe: SessionProbe, calibrated: @autoclosure () -> Bool)
        -> Bool
    {
        guard probe.showsDisplayAwake, probe.onConsole == true else { return false }
        return probe.screenLocked == false || (probe.screenLocked == nil && calibrated())
    }

    nonisolated static func confirmed(in directory: URL) -> Bool {
        func calibrated() -> Bool {
            guard let saved = FileLockCheckStore(dataDirectory: directory).read() else {
                return false
            }
            return saved.build == MacOSBuild().build()
        }
        return permits(SessionWatcher.currentProbe(), calibrated: calibrated())
    }

    private(set) var quitBlocked = false
    private let clipboard: @MainActor () -> NSPasteboard
    private var teardown: Task<Bool, Never>?
    private var panel: NSWindow?
    @ObservationIgnored private var pendingToken: String?
    private(set) var canCopy = false
    private var pasteChange: Int?
    private var queries: (@MainActor () -> RecallQueries)?
    private var available: (@Sendable () -> Bool)?
    private let blocked = OSAllocatedUnfairLock(initialState: true)
    private let imagesOn = OSAllocatedUnfairLock(initialState: false)
    private(set) var grant: RemoteGrant?
    private(set) var status = "Off"
    private(set) var suspended = true
    private(set) var imagesEnabled = false
    private(set) var stopping = false
    private(set) var invalid = false
    private(set) var lastHandshake: Date?
    private(set) var ready = false
    private var generation = UUID()
    private(set) var copyStatus = ""

    init(
        directory: URL,
        makeRoute: @escaping @MainActor (String) -> any RemoteRouting = {
            RemoteFunnel(expectedHost: $0)
        },
        proposedHost: @escaping @MainActor () async throws -> String = {
            try await RemoteFunnel.proposedHost()
        },
        clipboard: @escaping @MainActor () -> NSPasteboard = { .general }
    ) {
        self.makeRoute = makeRoute
        self.proposedHost = proposedHost
        self.clipboard = clipboard
        self.directory = directory
        grant = RemoteGrant.load(in: directory)
        invalid =
            grant == nil
            && FileManager.default.fileExists(atPath: RemoteGrant.file(in: directory).path)
        if invalid { status = "Unreadable pairing. Stop and pair again." }
    }

    var hasActiveRequests: Bool { endpoint?.hasActiveRequests == true }

    func configure(
        queries: @escaping @MainActor () -> RecallQueries,
        available: @escaping @Sendable () -> Bool
    ) {
        guard !quitting else { return }
        self.queries = queries
        self.available = available
        start()
    }

    func update(suspended: Bool, images: Bool) {
        let changed = imagesEnabled != images
        imagesEnabled = images
        imagesOn.withLock { $0 = images }
        guard changed || suspended != self.suspended else { return }
        self.suspended = suspended
        blocked.withLock { $0 = suspended }
        if suspended || changed {
            endpoint?.invalidateSessions()
            coordinator?.sessionChanged(locked: true)
        }
        if suspended {
            clearCopy()
            panel?.orderOut(nil)
        }
        coordinator?.sessionChanged(locked: suspended || !images)
    }

    func checkRoute() async {
        guard !checking, grant == nil, !quitting, !suspended else { return }
        let current = generation
        checking = true
        defer { checking = false }
        do {
            let host = try await proposedHost()
            guard current == generation, !quitting, !suspended else { return }
            proposed = host
            status = "Proposed URL • https://\(host):8443/mcp"
        } catch {
            guard current == generation else { return }
            status = (error as? FunnelProblem ?? .changed).message
        }
    }

    func pair(images: Bool, full: Bool) {
        guard let proposed, !quitting, grant == nil, !invalid, !stopping, queries != nil,
            !suspended, available?() == true,
            !images || imagesEnabled, images || !full
        else { return }
        let (pairing, token) = RemotePairing.create(fullImages: full)
        let saved = RemoteGrant(version: 1, host: proposed, pairing: pairing, images: images)
        do {
            try saved.save(in: directory)
        } catch {
            clearCopy()
            status = "Couldn’t save the pairing. Check the library folder."
            return
        }
        self.proposed = nil
        pendingToken = token
        canCopy = true
        grant = saved
        start()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(300))
            guard self?.grant == saved, self?.canCopy == true else { return }
            self?.clearCopy()
        }
    }

    func copyAuthorization() {
        guard ready, let token = pendingToken, let saved = grant, !suspended, available?() == true,
            !stopping, RemoteGrant.load(in: directory) == saved
        else { return }
        let board = clipboard()
        board.prepareForNewContents(with: .currentHostOnly)
        let item = NSPasteboardItem()
        item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        item.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
        item.setString("Bearer " + token, forType: .string)
        guard board.writeObjects([item]) else {
            copyStatus = "Couldn’t copy the header. Try again."
            return
        }
        pasteChange = board.changeCount
        pendingToken = nil
        canCopy = false
        copyStatus = "Authorization value copied once. Paste within 90 seconds."
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(90))
            guard self?.grant == saved else { return }
            self?.clearCopy()
        }
    }

    private func clearCopy() {
        pendingToken = nil
        canCopy = false
        copyStatus = ""
        guard let pasteChange else { return }
        let board = clipboard()
        if board.changeCount == pasteChange { board.clearContents() }
        self.pasteChange = nil
    }

    private func start() {
        guard !quitting, let grant, let available, endpoint == nil, !stopping,
            let queries = queries?()
        else {
            return
        }
        let host = OSAllocatedUnfairLock(initialState: Optional<String>.none)
        let (stream, feed) = AsyncStream.makeStream(of: VisualEvent.self)
        let deliveries = VisualDeliveries()
        let origin = grant.images ? AppDelegate.screenImageOrigin : nil
        let generation = self.generation
        let remote = RemoteMCP(
            queries: queries,
            pairing: grant.pairing,
            available: { [blocked, directory] in
                !blocked.withLock { $0 } && available() && RemoteGrant.load(in: directory) == grant
            },
            origin: origin,
            publicHost: { host.withLock { $0 } },
            imagesAllowed: { [imagesOn] in imagesOn.withLock { $0 } },
            initialized: { [weak self] in
                Task { @MainActor in
                    guard let self, self.generation == generation, self.ready else { return }
                    self.lastHandshake = Date()
                }
            },
            onEvent: {
                deliveries.note($0); feed.yield($0)
            }
        )
        if let gate = remote.gate, let origin {
            let review = VisualShareCoordinator(
                gate: gate,
                preview: { await queries.visualPreview(frameID: $0, region: $1, origin: origin) },
                present: { [window] in window.present($0) },
                dismiss: { [window] in window.dismiss() },
                regionSheet: VisualShareCoordinator.part,
                deliveries: deliveries
            )
            review.sessionChanged(locked: suspended || !imagesEnabled)
            review.start(stream)
            coordinator = review
        }
        endpoint = remote
        status = "Starting…"
        Task { [self] in
            do {
                let port = try await remote.start(port: 0)
                guard endpoint === remote else { remote.stop(); return }
                let funnel = makeRoute(grant.host)
                route = funnel
                funnel.start(port: port) { [weak self, weak funnel] message in
                    guard let self, let funnel, self.route === funnel else { return }
                    let dns = funnel.host == grant.host ? grant.host : nil
                    host.withLock { $0 = dns }
                    self.ready = dns != nil
                    if dns == nil { self.endpoint?.invalidateSessions() }
                    self.status = message
                }
            } catch {
                if endpoint === remote { status = "Couldn’t open the local listener. Retry." }
            }
        }
    }

    func shutdown() -> Task<Bool, Never> {
        quitting = true
        let closing = disconnect()
        return Task {
            let stopped = await closing.value
            if removalPending { removalPending = !RemoteGrant.remove(in: directory) }
            return stopped && !removalPending
        }
    }

    func quitFailed() {
        quitBlocked = true
        status =
            removalPending
            ? "Recording and access stopped. Recall couldn’t delete the saved pairing. Restore write access to the library and retry quitting."
            : "Recording and access stopped. Reconnect Tailscale so Recall can confirm route removal, then retry quitting."
        show()
    }

    private func disconnect(keepCopy: Bool = false) -> Task<Bool, Never> {
        if !keepCopy { clearCopy() }
        if let teardown { return teardown }
        generation = UUID()
        lastHandshake = nil
        ready = false
        let old = endpoint
        old?.revoke()
        endpoint = nil
        coordinator?.stop()
        coordinator = nil
        window.dismiss()
        let funnel = route
        route = nil
        stopping = true
        let task = Task {
            let stopped = await funnel?.stop() ?? true
            if stopped {
                old?.stop()
            } else {
                endpoint = old
                route = funnel
                status = "Access blocked. Check Tailscale and retry stopping the route."
            }
            stopping = false
            teardown = nil
            return stopped
        }
        teardown = task
        return task
    }

    func unconfigure() {
        queries = nil
        available = nil
        stop()
    }

    func stop() {
        let task = disconnect()
        removalPending = !RemoteGrant.remove(in: directory)
        invalid = removalPending
        grant = nil
        status =
            invalid ? "Removal failed. Retry Stop before quitting or access could resume." : "Off"
        Task { if !(await task.value) { invalid = true } }
    }

    func retry() {
        guard !quitting else { return }
        let task = disconnect(keepCopy: true)
        Task { if await task.value, !quitting { start() } }
    }

    func show() {
        if panel == nil {
            let frame = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 490, height: 540),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            frame.isReleasedWhenClosed = false
            frame.title = "Remote MCP"
            frame.sharingType = .none
            frame.contentView = NSHostingView(rootView: RemoteAccessView(access: self))
            frame.center()
            panel = frame
        }
        panel?.makeKeyAndOrderFront(nil)
    }
}

struct RemoteAccessView: View {
    let access: RemoteAccess
    @State private var images = false
    @State private var full = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Personal remote access").font(.title2.bold())
            Text(access.status).textSelection(.enabled)
            if access.suspended && !access.quitBlocked {
                Text(
                    "Access paused. Resume recording and unlock this Mac. If Recall cannot confirm the session, lock and unlock once while Recall is running."
                )
            }
            if access.quitBlocked {
                Text("Keep Recall open until cleanup succeeds.")
            } else if let grant = access.grant {
                if let last = access.lastHandshake {
                    Text("Last authenticated setup \(last.formatted())").font(.callout)
                } else if access.ready {
                    Text("Route ready. Waiting for the first client handshake.").font(.callout)
                }
                Text(
                    grant.images
                        ? (grant.pairing.fullImages
                            ? "Full saved images" : "Review each image request") : "Text only"
                )
                if grant.images && !access.imagesEnabled {
                    Text("Screen Images for AI Apps is off. Only text is available.")
                }
                if access.canCopy && access.ready {
                    Text(
                        "Copy the URL first. Copy the header once within five minutes. Save it in your password manager for additional clients."
                    )
                    Button("Copy Authorization Value") { access.copyAuthorization() }
                        .disabled(access.suspended || access.stopping)
                }
                if !access.copyStatus.isEmpty { Text(access.copyStatus).bold() }
                Text(
                    "Use Streamable HTTP with the Authorization header. If you lost the value, stop and pair again. Retry keeps the same key."
                )
                Text(
                    "All clients share this access across launches. Stop revokes the key for every client."
                )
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
                Text("Paste the value into a trusted client. Clipboard managers may retain it.")
                    .font(.caption)
            }
            Spacer()
            HStack {
                if access.quitBlocked {
                    Button("Retry Quit") { NSApp.terminate(nil) }
                } else if access.grant != nil || access.invalid {
                    Button("Stop and Revoke", role: .destructive) { access.stop() }
                    if access.grant != nil { Button("Retry Connection") { access.retry() } }
                } else if access.proposed == nil {
                    Button(access.checking ? "Checking…" : "Check Tailscale") {
                        Task { await access.checkRoute() }
                    }.disabled(access.suspended || access.checking)
                } else {
                    Button("Start Personal Funnel") {
                        access.pair(images: images, full: images && full)
                        images = false
                        full = false
                    }.disabled(access.suspended || (images && !access.imagesEnabled))
                }
            }.disabled(access.stopping)
        }.padding(24).frame(width: 490, height: 540)
    }
}
