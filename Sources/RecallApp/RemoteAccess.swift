import AppKit
import Observation
import RecallKit
import RecallServer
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
final class RemoteAccess: RemoteSetupModel {
    private let directory: URL
    private let window = VisualShareWindow()
    private var coordinator: VisualShareCoordinator?
    private var endpoint: RemoteMCP?
    private var route: (any RemoteRouting)?
    private let makeRoute: @MainActor (String) -> any RemoteRouting
    private let proposedHost: @MainActor () async throws -> String
    private(set) var proposed: String?
    private var routeCheck: UUID?
    var checking: Bool { routeCheck != nil }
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
    private let clipboard: RemoteClipboard
    private var teardown: Task<Bool, Never>?
    private var panel: NSWindow?
    @ObservationIgnored private var pendingToken: String?
    private(set) var canCopy = false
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
    var copyStatus: String { clipboard.authorizationStatus }
    var urlStatus: String { clipboard.urlStatus }

    var connection: RemoteSetupConnection? {
        guard let grant else { return nil }
        return RemoteSetupConnection(
            host: grant.host,
            verifiedHost: ready ? route?.host : nil,
            images: grant.images,
            fullImages: grant.pairing.fullImages
        )
    }

    init(
        directory: URL,
        makeRoute: @escaping @MainActor (String) -> any RemoteRouting = {
            RemoteFunnel(expectedHost: $0)
        },
        proposedHost: @escaping @MainActor () async throws -> String = {
            try await RemoteFunnel.proposedHost()
        },
        clipboard: RemoteClipboard = RemoteClipboard()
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
            resetProposal()
            clearCopy()
            panel?.orderOut(nil)
        }
        coordinator?.sessionChanged(locked: suspended || !images)
    }

    @discardableResult
    func checkRoute() -> Task<Void, Never>? {
        guard !checking, grant == nil, !invalid, !stopping, !quitting, !suspended else {
            return nil
        }
        resetProposal()
        let check = UUID()
        routeCheck = check
        status = "Checking Tailscale…"
        return Task { await confirmProposal(check) }
    }

    private func confirmProposal(_ check: UUID) async {
        guard routeCheck == check else { return }
        defer { if routeCheck == check { routeCheck = nil } }
        do {
            let host = try await proposedHost()
            guard routeCheck == check else { return }
            guard FunnelServer(host) != nil else { throw FunnelProblem.changed }
            proposed = host
            status = "Proposed URL"
        } catch {
            guard routeCheck == check else { return }
            status = (error as? FunnelProblem ?? .changed).message
        }
    }

    private func resetProposal() {
        if checking || proposed != nil { status = "Off" }
        routeCheck = nil
        proposed = nil
        clipboard.resetURLStatus()
    }

    func pair(images: Bool, full: Bool) {
        guard let proposed, !quitting, grant == nil, !invalid, !stopping, queries != nil,
            !suspended, available?() == true,
            !images || imagesEnabled, images || !full
        else { return }
        let (pairing, token) = RemotePairing.create(fullImages: full)
        let saved = RemoteGrant(version: 1, host: proposed, pairing: pairing, images: images)
        resetProposal()
        do {
            try saved.save(in: directory)
        } catch {
            clearCopy()
            status = "Couldn’t save the pairing. Check the library folder."
            return
        }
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

    func copyURL(_ expected: FunnelServer) {
        guard !quitting, server == expected, available?() != false,
            grant == nil || RemoteGrant.load(in: directory) == grant
        else {
            clipboard.urlUnavailable()
            return
        }
        clipboard.copyURL(expected)
    }

    func copyAuthorization() {
        guard let token = pendingToken, let saved = grant else { return }
        guard !quitting, ready, server != nil, available?() == true,
            RemoteGrant.load(in: directory) == saved,
            let item = Self.authorizationItem(for: token)
        else {
            clipboard.authorizationUnavailable()
            return
        }
        guard clipboard.copyAuthorization(item) else { return }
        pendingToken = nil
        canCopy = false
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(90))
            guard self?.grant == saved else { return }
            self?.clearCopy()
        }
    }

    static func authorizationItem(for token: String) -> NSPasteboardItem? {
        let item = NSPasteboardItem()
        return item.setString("Bearer " + token, forType: .string) ? item : nil
    }

    private func clearCopy() {
        pendingToken = nil
        canCopy = false
        clipboard.clearAuthorization()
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
                    guard let self, let funnel, self.route === funnel,
                        self.generation == generation
                    else { return }
                    let dns = funnel.host == grant.host ? grant.host : nil
                    host.withLock { $0 = dns }
                    self.ready = dns != nil
                    if dns == nil {
                        self.clipboard.resetURLStatus()
                        self.endpoint?.invalidateSessions()
                        self.status =
                            funnel.host == nil ? message : FunnelProblem.differentHost.message
                    } else {
                        self.status = "Route ready"
                    }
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
        resetProposal()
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
        guard !quitting, !stopping, grant != nil else { return }
        status = "Retrying connection…"
        let task = disconnect(keepCopy: true)
        Task { if await task.value, !quitting { start() } }
    }

    func setupClosed() {
        resetProposal()
    }

    func setupFocused() {
        clipboard.resetURLStatus()
        clipboard.refreshOwnership()
    }

    func show() {
        setupFocused()
        if panel == nil {
            let frame = makePanel()
            frame.center()
            panel = frame
        }
        panel?.makeKeyAndOrderFront(nil)
    }
}
