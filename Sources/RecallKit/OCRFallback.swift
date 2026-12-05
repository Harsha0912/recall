import Foundation
import RecallScreen

public final class OCRFallback: @unchecked Sendable {
    public struct Policy: Equatable, Sendable {
        public var minimumAccessibilityCharacters = 20
        public var fastPixelsPerPoint = 1.5
        public var fastInterval: TimeInterval = 5
        public var accurateInterval: TimeInterval = 20
        public var rememberedWindows = 32

        public init() {}

        public func accessibilityTextIsTooShort(_ text: String) -> Bool {
            var count = 0
            for character in text where !character.isWhitespace {
                count += 1
                if count >= minimumAccessibilityCharacters { return false }
            }
            return true
        }

        public func level(pixelsPerPoint: Double) -> VisionTextRecognizer.Level {
            pixelsPerPoint >= fastPixelsPerPoint ? .fast : .accurate
        }

        public func interval(for level: VisionTextRecognizer.Level) -> TimeInterval {
            level == .fast ? fastInterval : accurateInterval
        }
    }

    public enum Decision: Equatable, Sendable {
        case useAccessibility
        case waiting
        case unchanged
        case recognized(String)
    }

    public struct Counts: Equatable, Sendable {
        public var recognized = 0
        public var samePicture = 0
        public var cancelled = 0
        public var failed = 0
    }

    struct WindowKey: Hashable {
        var bundleID: String
        var processID: Int32
        var windowTitle: String
    }

    struct Memory {
        var lastStart: Date
        var lastPictureTime: Date
        var interval: TimeInterval = 0
        var fingerprint: PictureFingerprint?
        var text: String?
    }

    final class Job: @unchecked Sendable {
        let key: WindowKey
        let request: WindowRequest
        let previous: Memory?
        private let lock = NSLock()
        private var cancelled = false

        init(key: WindowKey, request: WindowRequest, previous: Memory?) {
            self.key = key
            self.request = request
            self.previous = previous
        }

        var isCancelled: Bool { lock.withLock { cancelled } }

        func cancel() { lock.withLock { cancelled = true } }
    }

    private let lock = NSLock()
    private let pixels: any WindowPixelSource
    private let recognizer: @Sendable (VisionTextRecognizer.Level) -> any TextRecognizing
    private let now: @Sendable () -> Date
    private let powerSaving: @Sendable () -> Bool
    private let queue: DispatchQueue
    private let group = DispatchGroup()
    public let policy: Policy

    private var onResult: @Sendable () -> Void = {}
    private var current: (key: WindowKey, notBefore: Date)?
    private var lastTickAt: Date?
    private var memory: [WindowKey: Memory] = [:]
    private var finished: (key: WindowKey, text: String)?
    private var job: Job?
    private var counts = Counts()

    public init(
        pixels: any WindowPixelSource,
        policy: Policy = Policy(),
        recognizer: @escaping @Sendable (VisionTextRecognizer.Level) -> any TextRecognizing = {
            VisionTextRecognizer(level: $0)
        },
        now: @escaping @Sendable () -> Date = { Date() },
        powerSaving: @escaping @Sendable () -> Bool = { OCRFallback.livePowerSaving() },
        queue: DispatchQueue = DispatchQueue(
            label: "io.github.harsha0912.recall.ocr",
            qos: .utility
        )
    ) {
        self.pixels = pixels
        self.policy = policy
        self.recognizer = recognizer
        self.now = now
        self.powerSaving = powerSaving
        self.queue = queue
    }

    public static func livePowerSaving() -> Bool {
        ProcessInfo.processInfo.isLowPowerModeEnabled || BatteryCheck.live.shouldWait
    }

    public func setResultHandler(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { onResult = handler }
    }

    public func consider(_ snapshot: ScreenSnapshot) -> Decision {
        let at = now()
        guard let place = snapshot.window,
            policy.accessibilityTextIsTooShort(snapshot.text)
        else {
            leaveWindow(at: at)
            return .useAccessibility
        }
        let key = WindowKey(
            bundleID: snapshot.bundleID,
            processID: place.processID,
            windowTitle: snapshot.windowTitle
        )
        let saving = powerSaving()
        return lock.withLock {
            decide(key: key, place: place, at: at, powerSaving: saving)
        }
    }

    public func leaveWindow(at date: Date? = nil) {
        lock.withLock {
            cancelJob()
            finished = nil
            current = nil
            lastTickAt = date ?? now()
        }
    }

    public func reset() {
        lock.withLock {
            cancelJob()
            finished = nil
            current = nil
            lastTickAt = now()
            memory = [:]
        }
    }

    public func counted() -> Counts {
        lock.withLock { counts }
    }

    public func jobsFinished() async {
        await withCheckedContinuation { continuation in
            group.notify(queue: .global(qos: .utility)) { continuation.resume() }
        }
    }

    private func decide(
        key: WindowKey,
        place: WindowPlace,
        at: Date,
        powerSaving: Bool
    ) -> Decision {
        if current?.key != key {
            cancelJob()
            finished = nil
            current = (key, lastTickAt ?? .distantPast)
        }
        lastTickAt = at
        if let done = finished, done.key == key {
            finished = nil
            return .recognized(done.text)
        }
        let remembered = memory[key]
        if powerSaving {
            return remembered == nil ? .useAccessibility : .unchanged
        }
        if job?.key == key {
            return .waiting
        }
        let request = WindowRequest(place: place, notBefore: current?.notBefore ?? at)
        guard let pictureTime = pixels.latestPictureTime(for: request) else {
            return remembered == nil ? .useAccessibility : .unchanged
        }
        if let remembered {
            if pictureTime <= remembered.lastPictureTime
                || at.timeIntervalSince(remembered.lastStart) < remembered.interval
            {
                return .unchanged
            }
        }
        start(key: key, request: request, at: at, pictureTime: pictureTime)
        return .waiting
    }

    private func start(key: WindowKey, request: WindowRequest, at: Date, pictureTime: Date) {
        let previous = memory[key]
        var next = previous ?? Memory(lastStart: at, lastPictureTime: pictureTime)
        next.lastStart = at
        next.lastPictureTime = pictureTime
        remember(next, for: key)
        let job = Job(key: key, request: request, previous: previous)
        self.job = job
        group.enter()
        queue.async { [self] in
            run(job)
            group.leave()
        }
    }

    private func run(_ job: Job) {
        guard !job.isCancelled, let picture = pixels.picture(for: job.request) else {
            finish(job, picture: nil, fingerprint: nil, text: nil, samePicture: false)
            return
        }
        let fingerprint = PictureFingerprint(picture.image)
        if let fingerprint, let previous = job.previous, let earlier = previous.fingerprint,
            let text = previous.text, fingerprint.looksLike(earlier)
        {
            finish(job, picture: picture, fingerprint: fingerprint, text: text, samePicture: true)
            return
        }
        guard !job.isCancelled else {
            finish(job, picture: nil, fingerprint: nil, text: nil, samePicture: false)
            return
        }
        let level = policy.level(pixelsPerPoint: picture.pixelsPerPoint)
        let text = try? recognizer(level).recognize(picture.image)
        finish(job, picture: picture, fingerprint: fingerprint, text: text, samePicture: false)
    }

    private func finish(
        _ job: Job,
        picture: WindowPicture?,
        fingerprint: PictureFingerprint?,
        text: String?,
        samePicture: Bool
    ) {
        let handler: (@Sendable () -> Void)? = lock.withLock {
            guard self.job === job, !job.isCancelled else {
                counts.cancelled += 1
                return nil
            }
            self.job = nil
            guard let picture else { return nil }
            var updated = memory[job.key] ?? Memory(lastStart: now(), lastPictureTime: .distantPast)
            updated.lastPictureTime = max(updated.lastPictureTime, picture.capturedAt)
            let level = policy.level(pixelsPerPoint: picture.pixelsPerPoint)
            updated.interval = policy.interval(for: level)
            guard let text else {
                counts.failed += 1
                remember(updated, for: job.key)
                return nil
            }
            updated.fingerprint = fingerprint
            updated.text = text
            remember(updated, for: job.key)
            if samePicture {
                counts.samePicture += 1
            } else {
                counts.recognized += 1
            }
            finished = (job.key, text)
            return onResult
        }
        handler?()
    }

    private func remember(_ entry: Memory, for key: WindowKey) {
        memory[key] = entry
        guard memory.count > policy.rememberedWindows,
            let oldest = memory.min(by: { $0.value.lastStart < $1.value.lastStart })?.key
        else { return }
        memory[oldest] = nil
    }

    private func cancelJob() {
        job?.cancel()
        job = nil
    }
}
