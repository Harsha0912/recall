import CoreGraphics
import Foundation
import RecallCore
import Testing

@testable import RecallKit
@testable import RecallScreen
@testable import RecallStorage

private let display = CGRect(x: 0, y: 0, width: 1_000, height: 800)
private let place = CGRect(x: 100, y: 100, width: 400, height: 300)
private let me: Int32 = 13

private struct Kept: Sendable {
    var content: Int
    var shows: Bool
    var marked: Bool
    var drawn: Double
    var saved: Double
}

private final class World: @unchecked Sendable {
    private let lock = NSLock()
    private var content = 0
    private var open = false
    private var filterShows = false
    private var changed = false
    private var updates: [(Double, Double)] = []
    private var kept: [Kept] = []
    private var pictures: [Date: (Int, Bool, Double)] = [:]
    private let begin = ContinuousClock.now
    private var refused: Set<Int> = []

    var at: Double { (ContinuousClock.now - begin) / .milliseconds(1) / 1_000 }

    func set(content: Int, refused isRefused: Bool = false) {
        lock.withLock {
            self.content = content
            open = true
            changed = true
            if isRefused { refused.insert(content) }
        }
    }
    func close() {
        lock.withLock {
            open = false
            changed = true
        }
    }
    func windows() -> [OnScreenWindow] {
        let notes = OnScreenWindow(windowID: 1, processID: 10, title: "Notes", frame: place)
        let search = OnScreenWindow(
            windowID: 9, processID: me, title: "Recall Search", frame: place, layer: 3)
        return lock.withLock { open } ? [search, notes] : [notes]
    }
    func takeChange() -> Bool {
        lock.withLock {
            defer { changed = false }
            return changed
        }
    }
    func draw() -> (Date, Int) {
        let time = at
        return lock.withLock {
            let id = Date(timeIntervalSince1970: 1_000_000 + Double(pictures.count))
            pictures[id] = (open ? content : -1, filterShows && open, time)
            return (id, content)
        }
    }
    func applied(_ shows: Bool, from: Double) {
        let now = at
        lock.withLock {
            filterShows = shows
            updates.append((from, now))
        }
    }
    func release(_ frames: [ScreenFrame]) {
        let now = at
        lock.withLock {
            for frame in frames {
                guard let made = pictures[frame.capturedAt] else { continue }
                kept.append(
                    Kept(
                        content: made.0, shows: made.1, marked: frame.ownWindow != nil,
                        drawn: made.2, saved: now))
            }
        }
    }
    var result: (kept: [Kept], updates: [(Double, Double)], refused: Set<Int>) {
        lock.withLock { (kept, updates, refused) }
    }
}

private func plan(_ own: [UInt32: UUID]) -> CaptureFilterPlan {
    CaptureFilterPlan.make(
        apps: [
            ScreenApp(processID: 10, bundleID: "com.apple.Notes"),
            ScreenApp(processID: me, bundleID: OwnApp.bundleID),
        ],
        windows: [
            ScreenWindow(windowID: 1, processID: 10, title: "Notes", frame: place),
            ScreenWindow(windowID: 9, processID: me, title: "Recall Search", frame: place),
        ],
        exclusions: .defaults,
        ownProcessID: me,
        ownBundleID: OwnApp.bundleID,
        ownWindows: own
    )
}

private struct Session {
    let world = World()
    let windows = OwnWindows()
    let recorder: OwnWindowRecorder
    let folder: URL
    let allowed: Moment
    let blocked: Moment

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-picture-times-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let folder = folder
        let key = DatabaseKey.random()
        let context = CaptureContext(
            config: RecallConfig(dataDirectory: folder),
            hardware: .heavy,
            database: try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()),
            mediaFiles: LazyMediaFiles {
                try EncryptedFileStore(
                    dataDirectory: folder, key: key,
                    playbackFolder: folder.appendingPathComponent("playback"))
            }
        )
        try JSONSerialization.data(withJSONObject: ["excludedBundleIDs": ["com.example.blocked"]])
            .write(to: folder.appendingPathComponent("config.json"))
        func moment(_ app: String, _ bundleID: String, _ days: Double) -> Moment {
            let time = Date().addingTimeInterval(-86_400 * days)
            return Moment(
                timestamp: time, appName: app, bundleID: bundleID, windowTitle: "Page",
                url: nil, text: "ledger", source: .accessibility,
                updatedAt: time.addingTimeInterval(5))
        }
        allowed = moment("Notes", "com.apple.Notes", 1)
        blocked = moment("Blocked", "com.example.blocked", 3)
        try context.database.moments.insert(allowed)
        try context.database.moments.insert(blocked)
        recorder = OwnWindowRecorder(
            context: context, windows: windows, now: { Date() })
    }

    func show(_ content: Int, refused: Bool = false) {
        world.set(content: content, refused: refused)
        recorder.hold()
        recorder.show(
            OwnWindowView(
                windowID: 9, title: "Quick Search", text: "words \(content)",
                moments: [refused ? blocked : allowed]))
    }

    func close() {
        world.close()
        recorder.show(nil)
    }
}

private func rest(_ seconds: Double) async {
    try? await Task.sleep(for: .milliseconds(Int(seconds * 1_000)))
}

private func typing(_ session: Session, from: Int, for seconds: Double, every: Double = 0.18) async
    -> Int
{
    var content = from
    let start = session.world.at
    while session.world.at - start < seconds {
        content += 1
        session.show(content)
        await rest(every)
    }
    return content
}

private func run(update: Double, _ script: @Sendable (Session) async -> Double) async throws
    -> (World, Double, [FrameDrop: Int])
{
    let session = try Session()
    defer { try? FileManager.default.removeItem(at: session.folder) }
    let world = session.world
    let own = session.windows
    let flow = FrameFlow(
        maxFramesPerSecond: 1, displays: 1, exclusions: .defaults, ledger: FrameLedger(),
        listWindows: { world.windows() }, ownWindows: own)
    await flow.started(plan: plan([:]), displays: [1])
    let refresher = CoalescingRefresh {
        let started = ContinuousClock.now
        await rest(0.08)
        let listed = world.windows().map {
            ScreenWindow(
                windowID: $0.windowID, processID: $0.processID, title: $0.title, frame: $0.frame)
        }
        let target = own.streamed(among: listed, ownProcessID: me)
        let made = await flow.surveyed(startedAt: started, plan: plan(target), displays: [1]) {
            _ in
            let from = world.at
            await rest(update)
            world.applied(!target.isEmpty, from: from)
            return true
        }
        world.release(made.released)
    }
    own.onChange { Task { await refresher.request() } }
    let periodic = Task {
        while !Task.isCancelled {
            await rest(2)
            flow.gate.lookForOwnWindow()
            await refresher.request()
        }
    }
    let steady = Task {
        while !Task.isCancelled {
            await rest(1)
            let isNew = world.takeChange()
            let ticket = isNew ? nil : flow.fillTicket(onDisplay: 1, at: display)
            guard isNew || ticket != nil else { continue }
            let (id, content) = world.draw()
            let drawnAt = ContinuousClock.now
            await rest(0.05)
            guard
                let buffer = PixelBuffers.make(
                    width: 64, height: 64,
                    draw: {
                        $0.setFillColor(gray: Double(content % 10) / 10, alpha: 1)
                        $0.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
                    })
            else { continue }
            var frame = ScreenFrame(
                pixelBuffer: buffer, capturedAt: id, displayID: 1,
                origin: ticket == nil ? .stream : .snapshot)
            frame.drawnAt = drawnAt
            frame.fillTicket = ticket
            if flow.arrived(frame, onDisplayAt: display) {
                Task { await refresher.request() }
            }
        }
    }
    try await session.recorder.start()
    var state = RecordingState()
    state.ownWindows = .always
    await session.recorder.apply(state)
    await rest(1)
    let mark = await script(session)
    periodic.cancel()
    steady.cancel()
    await rest(update + 1)
    await session.recorder.stop()
    return (world, mark, flow.ledger.snapshot.drops)
}

private let scripts: [(String, @Sendable (Session) async -> Double)] = [
    (
        "a  type 5 s at once, then stop",
        { session in
            session.show(1)
            await rest(0.5)
            _ = await typing(session, from: 1, for: 5)
            let stopped = session.world.at
            await rest(30)
            return stopped
        }
    ),
    (
        "a2 look 3 s, type 5 s, then stop",
        { session in
            session.show(1)
            await rest(3)
            _ = await typing(session, from: 1, for: 5)
            let stopped = session.world.at
            await rest(30)
            return stopped
        }
    ),
    (
        "b  type 20 s without stopping",
        { session in
            session.show(1)
            await rest(0.5)
            let from = session.world.at
            _ = await typing(session, from: 1, for: 20)
            session.close()
            await rest(12)
            return from
        }
    ),
    (
        "b2 type 20 s with a 1.4 s pause after each word",
        { session in
            session.show(1)
            await rest(0.5)
            let from = session.world.at
            var content = 1
            while session.world.at - from < 20 {
                content = await typing(session, from: content, for: 0.9)
                await rest(1.4)
            }
            session.close()
            await rest(12)
            return from
        }
    ),
    (
        "c  open a result with a picture",
        { session in
            session.show(1)
            await rest(14)
            session.recorder.hold()
            await rest(0.8)
            let opened = session.world.at
            session.show(2)
            await rest(25)
            return opened
        }
    ),
    (
        "d  look 4 s, type 8 s, look 1.3 s, close",
        { session in
            session.show(1)
            await rest(4)
            let from = session.world.at
            let last = await typing(session, from: 1, for: 8)
            session.show(last + 1)
            await rest(1.3)
            session.close()
            await rest(12)
            return from
        }
    ),
    (
        "e  every third page refused, 2 s each",
        { session in
            for content in 1...14 {
                session.show(content, refused: content % 3 == 0)
                await rest(2)
            }
            session.close()
            await rest(10)
            return 0
        }
    ),
]

@Test func pictureTimes() async throws {
    let label = ProcessInfo.processInfo.environment["PICTURE_LABEL"] ?? "?"
    let lines = try await withThrowingTaskGroup(of: String.self) { group in
        for (name, script) in scripts {
            for update in [4.0, 5.0, 6.0] {
                for turn in 1...2 {
                    group.addTask {
                        let (world, mark, drops) = try await run(update: update, script)
                        let (kept, updates, refused) = world.result
                        let good = kept.filter { $0.shows && $0.drawn >= mark }
                        let first = good.first.map {
                            String(
                                format: "first %.1f s, saved %.1f s", $0.drawn - mark,
                                $0.saved - mark)
                        }
                        let leaked = kept.filter { $0.shows && refused.contains($0.content) }
                        let empty = kept.filter { $0.marked && !$0.shows }
                        let spent = updates.reduce(0) { $0 + $1.1 - $1.0 }
                        let why = drops.sorted { $0.key < $1.key }
                            .map { "\($0.value) \($0.key.rawValue)" }.joined(separator: ", ")
                        #expect(leaked.isEmpty)
                        return
                            "TIMES \(label) | \(name) | update \(Int(update)) s run \(turn) | \(first ?? "NO PICTURE") | \(good.count) showing it | \(empty.count) marked without it | \(leaked.count) refused kept | \(updates.count) updates, \(String(format: "%.0f", spent)) s | \(why)"
                    }
                }
            }
        }
        var lines: [String] = []
        for try await line in group { lines.append(line) }
        return lines.sorted()
    }
    for line in lines { print(line) }
}
