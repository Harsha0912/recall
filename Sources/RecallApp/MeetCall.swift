import AppKit
import Darwin
import RecallCore
import RecallScreen
import os

nonisolated enum MeetBrowser: String, Sendable {
    case chrome = "com.google.Chrome"
    case safari = "com.apple.Safari"

    init?(audioBundle: String) {
        switch audioBundle {
        case Self.chrome.rawValue, Self.chrome.rawValue + ".helper": self = .chrome
        case "com.apple.WebKit.GPU": self = .safari
        default: return nil
        }
    }

    var hasConnectionSignal: Bool { self == .chrome }
}

nonisolated struct MeetSource: Equatable, Sendable {
    let browser: MeetBrowser
    let pid: Int32
    let audio: Int32

    init(browser: MeetBrowser, pid: Int32, audio: Int32) {
        self.browser = browser
        self.pid = pid
        self.audio = audio
    }

    init?(audio: Int32, bundle: String) {
        guard let browser = MeetBrowser(audioBundle: bundle) else { return nil }
        let running = NSRunningApplication.runningApplications(
            withBundleIdentifier: browser.rawValue
        ).map(\.processIdentifier)
        let owner: Int32? =
            switch browser {
            case .chrome: running.first { $0 == audio || $0 == Self.parent(of: audio) }
            case .safari: running.count == 1 ? running[0] : nil
            }
        guard let owner else { return nil }
        self.init(browser: browser, pid: owner, audio: audio)
    }

    static func parent(of pid: Int32) -> Int32? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_ppid > 1
        else { return nil }
        return Int32(info.pbi_ppid)
    }
}

nonisolated final class MeetCall: Sendable {
    typealias Look = @Sendable () -> CallPageState

    private struct Work: Equatable {
        let source: MeetSource
        let since: ContinuousClock.Instant
    }

    private struct State {
        var source: MeetSource?
        var look: Look?
        var good: ContinuousClock.Instant?
        var working: Work?
        var looked: ContinuousClock.Instant?
    }

    static let shared = MeetCall()
    static let connectionName = "WebRTC has active PeerConnections"
    static let button = "Leave call"
    static let patience: Duration = .seconds(6)

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let heard = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)
    private let now: @Sendable () -> ContinuousClock.Instant
    private let find: @Sendable (MeetSource) -> Look?
    private let run: @Sendable (@escaping @Sendable () -> Void) -> Void

    init(
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        find: @escaping @Sendable (MeetSource) -> Look? = { MeetCall.page(in: $0) },
        run: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { work in
            Task.detached(priority: .utility) { work() }
        }
    ) {
        self.now = now
        self.find = find
        self.run = run
    }

    func renewSound(
        of endpoint: MeetingEndpoint,
        bundleID: String,
        hidden: () throws -> ShareFilter,
        at date: Date = Date(),
        update: () -> Bool
    ) -> Bool {
        guard endpoint.app == .meet else { return update() }
        guard let filter = try? hidden(),
            Self.mayHear(bundleID: bundleID, hidden: filter, at: date)
        else { return false }
        let instant = now()
        heard.withLock { $0 = instant }
        return update()
    }

    var hearsBrowser: Bool {
        let instant = now()
        return heard.withLock { $0.map { instant - $0 < .seconds(60) } == true }
    }

    static func room(_ address: String) -> String? {
        guard let parts = URLComponents(string: address), parts.scheme?.lowercased() == "https",
            parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443,
            parts.host?.lowercased() == "meet.google.com",
            let match = parts.path.lowercased().wholeMatch(
                of: /\/([a-z]{3}-[a-z]{4}-[a-z]{3})\/?/
            )
        else { return nil }
        return String(match.1)
    }

    static func mayHear(bundleID: String, hidden: ShareFilter, at date: Date) -> Bool {
        !hidden.hides(
            bundleID: bundleID,
            url: "https://meet.google.com/",
            at: date,
            through: date
        )
    }

    static func only(_ sources: [MeetSource]) -> MeetSource? {
        sources.count == 1 ? sources[0] : nil
    }

    private static func page(in source: MeetSource) -> Look? {
        let page = BrowserCallPage.find(
            in: source.pid,
            button: button,
            needsButton: !source.browser.hasConnectionSignal,
            commonTitles: ["meet", "google meet"],
            room: room
        )
        guard let page else { return nil }
        return { page.look() }
    }

    func isLive(_ source: MeetSource?, connected: Set<Int32>) -> Bool {
        let instant = now()
        guard let source,
            !source.browser.hasConnectionSignal || connected.contains(source.pid)
        else {
            state.withLockUnchecked { $0 = State() }
            return false
        }
        let (live, work) = state.withLockUnchecked { state -> (Bool, Bool) in
            if state.source != source { state = State(source: source) }
            var live = false
            if state.look != nil {
                live = state.good.map { instant - $0 < Self.patience } == true
                if !live {
                    state = State(source: source, looked: instant)
                    return (false, false)
                }
            }
            if let working = state.working, instant - working.since < .seconds(10) {
                return (live, false)
            }
            let pause: Duration = live ? .milliseconds(900) : .seconds(3)
            if let looked = state.looked, instant - looked < pause { return (live, false) }
            state.working = Work(source: source, since: instant)
            return (live, true)
        }
        if work { run { [self] in check(Work(source: source, since: instant)) } }
        return live
    }

    private func check(_ work: Work) {
        let known = state.withLockUnchecked { $0.working == work ? $0.look : nil }
        let look = known ?? find(work.source)
        let seen = known.map { $0() } ?? (look == nil ? .gone : .open)
        let instant = now()
        state.withLockUnchecked { state in
            guard state.working == work else { return }
            state.working = nil
            state.looked = instant
            switch seen {
            case .open:
                state.look = look
                state.good = work.since
            case .gone:
                state.look = nil
                state.good = nil
            case .unreadable: break
            }
        }
    }
}
