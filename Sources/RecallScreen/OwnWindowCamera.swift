import CoreGraphics
import CoreVideo
import Foundation
import RecallCore

struct OwnWindowPicture: @unchecked Sendable {
    var pixelBuffer: CVPixelBuffer
    var displayID: UInt32
    var capturedAt = Date()
    var drawnAt = ContinuousClock.now
    var pointer: CGPoint?
}

final class OwnWindowCamera: @unchecked Sendable {
    typealias Take = @Sendable (UInt32, @escaping @Sendable () -> Bool) async -> OwnWindowPicture?

    static let spacing: Duration = .milliseconds(500)
    static let interval: Duration = .seconds(1)
    static let nap: Duration = .milliseconds(50)
    static let retry: Duration = .milliseconds(100)
    static let idle: Duration = .milliseconds(250)
    static let longest: Duration = .seconds(10)
    static let pointerRest: Duration = .milliseconds(200)
    static let pointerSpacing: Duration = .milliseconds(950)
    static let pointerStep: CGFloat = 4
    static let pointerJitter: CGFloat = 2

    private struct Last {
        var approval: OwnWindows.Approved?
        var asked: ContinuousClock.Instant?
        var drawn: ContinuousClock.Instant?
        var token: UUID?
        var thumbnail: LumaThumbnail?
        var delivered: ContinuousClock.Instant?
        var pointer: CGPoint?
        var pointerAsked: CGPoint?
        var pointerSeen: CGPoint?
        var pointerSince = ContinuousClock.now

        mutating func restingPointer(
            _ place: CGPoint?,
            at now: ContinuousClock.Instant
        ) -> CGPoint? {
            if place == nil
                || OwnWindowCamera.isElsewhere(
                    place,
                    than: pointerSeen,
                    by: OwnWindowCamera.pointerJitter
                )
            {
                pointerSeen = place
                pointerSince = now
            }
            return now - pointerSince >= OwnWindowCamera.pointerRest ? place : nil
        }
    }

    private let windows: OwnWindows
    private let take: Take
    private let isBlocked: @Sendable () -> Bool
    private let isIdle: @Sendable () -> Bool
    private let pointer: @Sendable () -> CGPoint?
    private let deliver: @Sendable (ScreenFrame) -> Void
    private let deadline = CaptureDeadline()
    private let lock = NSLock()
    private var worker: Task<Void, Never>?
    private var delivered: (token: UUID, at: ContinuousClock.Instant)?
    private var isStopped = false

    init(
        windows: OwnWindows,
        isBlocked: @escaping @Sendable () -> Bool = { false },
        isIdle: @escaping @Sendable () -> Bool = { false },
        pointer: @escaping @Sendable () -> CGPoint? = { nil },
        take: @escaping Take,
        deliver: @escaping @Sendable (ScreenFrame) -> Void
    ) {
        self.windows = windows
        self.isBlocked = isBlocked
        self.isIdle = isIdle
        self.pointer = pointer
        self.take = take
        self.deliver = deliver
    }

    func look() {
        lock.withLock {
            guard !isStopped, worker == nil, windows.approved() != nil else { return }
            worker = Task { [weak self] in await self?.work() }
        }
    }

    func stop() {
        lock.withLock {
            isStopped = true
            worker?.cancel()
            worker = nil
        }
    }

    private func isFinished() -> Bool {
        lock.withLock {
            guard !isStopped else { return true }
            guard windows.approved() == nil else { return false }
            worker = nil
            return true
        }
    }

    private func work() async {
        var last = Last()
        if let delivered = lock.withLock({ delivered }) {
            last.token = delivered.token
            last.delivered = delivered.at
        }
        while !Task.isCancelled {
            guard let shown = windows.approved() else {
                if isFinished() { return }
                continue
            }
            let now = ContinuousClock.now
            let isSame = shown == last.approval
            let resting = last.restingPointer(pointer(), at: now)
            let isPointed = isSame && Self.isElsewhere(resting, than: last.pointerAsked)
            let wait = isPointed ? Self.spacing : isSame ? Self.interval : Self.retry
            let due = [
                last.asked.map { $0 + wait },
                isPointed ? last.delivered.map { $0 + Self.pointerSpacing } : nil,
                last.drawn.map { $0 + Self.spacing },
            ].compactMap { $0 }.max()
            if let due, now < due {
                try? await Task.sleep(for: min(due - now, Self.nap))
                continue
            }
            if isSame, isIdle() {
                try? await Task.sleep(for: Self.idle)
                continue
            }
            await picture(of: shown, asked: now, resting: resting, last: &last)
        }
    }

    private static func isElsewhere(
        _ place: CGPoint?,
        than other: CGPoint?,
        by step: CGFloat = pointerStep
    ) -> Bool {
        guard let place else { return false }
        guard let other else { return true }
        return hypot(place.x - other.x, place.y - other.y) >= step
    }

    private func picture(
        of shown: OwnWindows.Approved,
        asked: ContinuousClock.Instant,
        resting: CGPoint?,
        last: inout Last
    ) async {
        last.approval = shown
        last.asked = asked
        last.pointerAsked = resting
        let (take, windows, isBlocked) = (take, windows, isBlocked)
        let isCurrent: @Sendable () -> Bool = { windows.approved() == shown && !isBlocked() }
        guard isCurrent(),
            let taken = try? await deadline.run(
                within: Self.longest,
                { await take(shown.windowID, isCurrent) }
            ), isCurrent()
        else { return }
        last.drawn = taken.drawnAt
        let thumbnail = LumaThumbnail(pixelBuffer: taken.pixelBuffer)
        let isPointed = resting != nil && Self.isElsewhere(taken.pointer, than: last.pointer)
        let isSpaced = last.delivered.map { taken.drawnAt - $0 >= Self.pointerSpacing } ?? true
        if last.token == shown.token, let before = last.thumbnail, let thumbnail,
            thumbnail.changedFraction(
                comparedTo: before,
                level: FrameKeeper.defaultChangeLevel
            ) < FrameKeeper.defaultMinChangedFraction, !isPointed || !isSpaced
        {
            if isPointed { last.pointerAsked = nil }
            return
        }
        let isTooSoon = last.token == shown.token && !isSpaced
        let mayDeliver = lock.withLock {
            if !isStopped { delivered = (shown.token, taken.drawnAt) }
            return !isStopped
        }
        guard mayDeliver else { return }
        last.token = shown.token
        last.thumbnail = thumbnail
        last.delivered = taken.drawnAt
        last.pointer = isTooSoon ? nil : taken.pointer
        if isTooSoon { last.pointerAsked = nil }
        var frame = ScreenFrame(
            pixelBuffer: taken.pixelBuffer,
            capturedAt: taken.capturedAt,
            displayID: taken.displayID,
            heldAt: taken.drawnAt,
            origin: .snapshot
        )
        frame.filter = FilterInEffect(onlyOwnWindow: shown.windowID)
        frame.ownWindow = shown.token
        frame.apps = VisibleApps(bundleIDs: [OwnApp.bundleID], browserWindows: 0)
        frame.shareApps = frame.apps
        deliver(frame)
    }
}

final class OwnWindowPictures: @unchecked Sendable {
    static let most = 16

    private let lock = NSLock()
    private var waiting: [ScreenFrame] = []

    var count: Int { lock.withLock { waiting.count } }

    func add(_ frame: ScreenFrame) -> Bool {
        lock.withLock {
            waiting.append(frame)
            guard waiting.count > Self.most else { return true }
            waiting.removeFirst()
            return false
        }
    }

    func take(upTo time: ContinuousClock.Instant) -> [ScreenFrame] {
        lock.withLock {
            let ready = waiting.filter { $0.heldAt <= time }
            waiting.removeAll { $0.heldAt <= time }
            return ready
        }
    }

    func reset() { lock.withLock { waiting = [] } }
}
