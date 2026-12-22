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

nonisolated struct MeetCheck: Equatable, Sendable {
    var call: MeetingEndpoint?
    var isGap = false
}

nonisolated final class MeetCall: Sendable {
    typealias Look = @Sendable (MeetSource, MeetingAccess, _ known: String?) -> OpenPage

    private struct Work {
        let source: MeetSource
        let known: String?
        let since: ContinuousClock.Instant
    }

    private struct State {
        var joined: (source: MeetSource, room: String, checked: ContinuousClock.Instant)?
        var last: (source: MeetSource, live: ContinuousClock.Instant)?
        var seen: ContinuousClock.Instant?
        var looking: (source: MeetSource, since: ContinuousClock.Instant)?
        var looked: ContinuousClock.Instant?
    }

    static let shared = MeetCall()
    static let site = "https://meet.google.com/"
    static let connectionName = "WebRTC has active PeerConnections"
    static let button = "Leave call"
    static let gap: Duration = .seconds(10)

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let now: @Sendable () -> ContinuousClock.Instant
    private let look: Look
    private let run: @Sendable (@escaping @Sendable () -> Void) -> Void

    init(
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        look: @escaping Look = { MeetCall.look(in: $0, access: $1, known: $2) },
        run: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { work in
            Task.detached(priority: .utility) { work() }
        }
    ) {
        self.now = now
        self.look = look
        self.run = run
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

    static func only(_ sources: [MeetSource]) -> MeetSource? {
        sources.count == 1 ? sources[0] : nil
    }

    private static func look(in source: MeetSource, access: MeetingAccess, known: String?)
        -> OpenPage
    {
        BrowserPages.find(
            in: source.pid,
            known: known,
            button: button,
            needsButton: !source.browser.hasConnectionSignal,
            mayRead: { access.mayRead(windowTitle: $0) },
            name: room
        )
    }

    func check(
        _ source: MeetSource?,
        playing: Set<Int32> = [],
        connected: Set<Int32>,
        access: () -> MeetingAccess?
    ) -> MeetCheck {
        let instant = now()
        let browser = source?.browser ?? state.withLock { $0.last?.source.browser }
        guard let browser else { return MeetCheck() }
        guard let access = access(), access.offersMeet(in: browser) else {
            state.withLock { $0 = State() }
            return MeetCheck()
        }
        let (answer, work) = state.withLock { state -> (MeetCheck, Work?) in
            if let seen = state.seen, instant - seen >= .seconds(3) { state = State() }
            state.seen = instant
            guard let source,
                !source.browser.hasConnectionSignal || connected.contains(source.pid)
            else {
                let isGap = state.last.map { last in
                    guard !last.source.browser.hasConnectionSignal else {
                        return connected.contains(last.source.pid)
                    }
                    return playing.contains(last.source.pid) || instant - last.live < Self.gap
                }
                state = isGap == true ? State(last: state.last, seen: instant) : State()
                return (MeetCheck(isGap: isGap == true), nil)
            }
            if let joined = state.joined,
                joined.source != source || instant - joined.checked >= .seconds(10)
            {
                state.joined = nil
            }
            var answer = MeetCheck()
            if let joined = state.joined {
                state.last = (source, instant)
                answer.call = MeetingEndpoint(
                    app: .meet,
                    pid: source.pid,
                    call: joined.room.hashValue
                )
            }
            if let looking = state.looking, instant - looking.since < .seconds(10) {
                return (answer, nil)
            }
            let pause: Duration = state.joined == nil ? .seconds(3) : .seconds(2)
            if let looked = state.looked, instant - looked < pause { return (answer, nil) }
            state.looking = (source, instant)
            return (answer, Work(source: source, known: state.joined?.room, since: instant))
        }
        if let work {
            run { [self] in finish(look(work.source, access, work.known), of: work) }
        }
        return answer
    }

    private func finish(_ page: OpenPage, of work: Work) {
        let instant = now()
        state.withLock { state in
            guard let looking = state.looking, looking.source == work.source,
                looking.since == work.since
            else { return }
            state.looking = nil
            state.looked = instant
            switch page {
            case .found(let room): state.joined = (work.source, room, instant)
            case .none: state.joined?.checked = instant
            case .unclear: state.joined = nil
            }
        }
    }
}
