import AppKit
import Darwin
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

    var callButton: String? {
        switch self {
        case .chrome: nil
        case .safari: "Leave call"
        }
    }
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
    private struct State {
        var joined: MeetSource?
        var seen: ContinuousClock.Instant?
        var looking: (source: MeetSource, since: ContinuousClock.Instant)?
        var looked: ContinuousClock.Instant?
    }

    static let shared = MeetCall()
    static let connectionName = "WebRTC has active PeerConnections"

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let now: @Sendable () -> ContinuousClock.Instant
    private let isOpen: @Sendable (MeetSource) -> Bool
    private let run: @Sendable (@escaping @Sendable () -> Void) -> Void

    init(
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        isOpen: @escaping @Sendable (MeetSource) -> Bool = { MeetCall.isOpen(in: $0) },
        run: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { work in
            Task.detached(priority: .utility) { work() }
        }
    ) {
        self.now = now
        self.isOpen = isOpen
        self.run = run
    }

    static func isRoom(_ address: String) -> Bool {
        guard let parts = URLComponents(string: address), parts.scheme?.lowercased() == "https",
            parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443,
            parts.host?.lowercased() == "meet.google.com"
        else { return false }
        return parts.path.lowercased().wholeMatch(of: /\/[a-z]{3}-[a-z]{4}-[a-z]{3}\/?/) != nil
    }

    static func only(_ sources: [MeetSource]) -> MeetSource? {
        sources.count == 1 ? sources[0] : nil
    }

    private static func isOpen(in source: MeetSource) -> Bool {
        BrowserPages.isOpen(in: source.pid, button: source.browser.callButton, where: isRoom)
    }

    func isLive(_ source: MeetSource?, connected: Set<Int32>) -> Bool {
        let instant = now()
        guard let source, source.browser.callButton != nil || connected.contains(source.pid) else {
            state.withLock { state in
                state.joined = nil
                state.looking = nil
                state.looked = nil
            }
            return false
        }
        let (live, look) = state.withLock { state -> (Bool, Bool) in
            if state.joined == source, let seen = state.seen, instant - seen < .seconds(3) {
                state.seen = instant
                return (true, false)
            }
            state.joined = nil
            if let looking = state.looking, instant - looking.since < .seconds(10) {
                return (false, false)
            }
            if let looked = state.looked, instant - looked < .seconds(3) { return (false, false) }
            state.looking = (source, instant)
            return (false, true)
        }
        if look { run { [self] in finish(source, since: instant) } }
        return live
    }

    private func finish(_ source: MeetSource, since: ContinuousClock.Instant) {
        let found = isOpen(source)
        let instant = now()
        state.withLock { state in
            guard let looking = state.looking, looking.source == source, looking.since == since
            else { return }
            state.looking = nil
            state.looked = instant
            guard found else { return }
            state.joined = source
            state.seen = instant
        }
    }
}
