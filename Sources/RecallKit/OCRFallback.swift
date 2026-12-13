import Foundation
import RecallScreen

public final class OCRFallback: @unchecked Sendable {
    public struct Policy: Equatable, Sendable {
        public var minimumAccessibilityCharacters = 20
        public var interval: TimeInterval = 5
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
    }

    public struct Counts: Equatable, Sendable {
        public var wanted = 0
        public var noFrame = 0
        public var started = 0
        public var recognized = 0
        public var samePicture = 0
        public var cancelled = 0
        public var failed = 0
    }

    struct WindowKey: Hashable {
        var bundleID: String
        var url: String?
        var windowID: UInt32
        var place: WindowPlace
        var emptyDocument: Bool

        func hash(into hasher: inout Hasher) {
            hasher.combine(bundleID)
            hasher.combine(url)
            hasher.combine(windowID)
            hasher.combine(emptyDocument)
            hasher.combine(place.processID)
            hasher.combine(place.title)
            hasher.combine(place.frame.minX)
            hasher.combine(place.frame.minY)
            hasher.combine(place.frame.width)
            hasher.combine(place.frame.height)
        }
    }

    struct Memory {
        var lastStart: Date
        var accessibilityHash: Int?
        var pictureTime = Date.distantPast
        var fingerprint: PictureFingerprint?
        var text: String?
    }

    struct Current {
        var key: WindowKey
        var accessibilityHash: Int
        var notBefore: Date
        var confirmed = false
        var needsFollowUp = false
    }

    enum Outcome {
        case noPicture
        case cancelled
        case failed(Date)
        case samePicture(Date)
        case recognized(String, PictureFingerprint?, Date)
    }

    final class Job: Sendable {
        let key: WindowKey
        let request: WindowRequest
        let pictureTime: Date
        let cancel = RecognitionCancel()

        init(key: WindowKey, request: WindowRequest, pictureTime: Date) {
            self.key = key
            self.request = request
            self.pictureTime = pictureTime
        }
    }

    public static let queue = DispatchQueue(
        label: "io.github.harsha0912.recall.ocr",
        qos: .utility
    )

    private let lock = NSLock()
    private let pixels: any WindowPixelSource
    private let recognizer: any TextRecognizing
    private let now: @Sendable () -> Date
    private let run: @Sendable (@escaping @Sendable () -> Void) -> Void
    public let policy: Policy

    private var current: Current?
    private var lastTickAt: Date?
    private var memory: [WindowKey: Memory] = [:]
    private var job: Job?
    private var counts = Counts()

    public init(
        pixels: any WindowPixelSource,
        recognizer: any TextRecognizing = VisionTextRecognizer(),
        policy: Policy = Policy(),
        now: @escaping @Sendable () -> Date = { Date() },
        run: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = {
            OCRFallback.queue.async(execute: $0)
        }
    ) {
        self.pixels = pixels
        self.recognizer = recognizer
        self.policy = policy
        self.now = now
        self.run = run
    }

    var browserCounts: BrowserReadCounts? { (pixels as? RecentFrames)?.verification }

    public func text(for snapshot: ScreenSnapshot) -> String? {
        let at = now()
        guard let place = snapshot.window, snapshot.pixelText != .blocked,
            snapshot.pixelText == .emptyDocument
                || policy.accessibilityTextIsTooShort(snapshot.text),
            let windowID = pixels.frontWindowID(for: place)
        else {
            if snapshot.pixelText == .emptyDocument { browserCounts?.record(.frontMismatch) }
            leaveWindow(at: at)
            return nil
        }
        let key = WindowKey(
            bundleID: snapshot.bundleID,
            url: snapshot.url,
            windowID: windowID,
            place: place,
            emptyDocument: snapshot.pixelText == .emptyDocument
        )
        let accessibilityHash = snapshot.text.hashValue
        let started = lock.withLock {
            schedule(key: key, accessibilityHash: accessibilityHash, at: at)
        }
        if let started {
            run { [self] in perform(started) }
        }
        let confirmed = lock.withLock {
            current?.needsFollowUp = job != nil
            return current?.confirmed == true
        }
        guard confirmed, pixels.frontWindowID(for: place) == windowID else { return nil }
        return lock.withLock {
            confirmedText(for: key, accessibilityHash: accessibilityHash)
        }
    }

    var needsFollowUp: Bool {
        lock.withLock { current?.needsFollowUp == true }
    }

    public func leaveWindow(at date: Date? = nil) {
        let at = date ?? now()
        lock.withLock {
            cancelJob()
            current = nil
            lastTickAt = at
        }
    }

    public func reset() {
        lock.withLock {
            cancelJob()
            current = nil
            lastTickAt = now()
            memory = [:]
        }
    }

    public func counted() -> Counts {
        lock.withLock { counts }
    }

    public func statusNote() -> String {
        let counts = counted()
        let reads = counts.recognized == 1 ? "1 read" : "\(counts.recognized) reads"
        guard counts.recognized == 0 else { return "OCR: \(reads)" }
        let why =
            if counts.wanted == 0 {
                "no eligible window yet"
            } else if counts.started == 0 {
                "no recorded frame of the window yet"
            } else if counts.failed > 0 {
                "Vision failed"
            } else {
                "the window changed before a read finished"
            }
        return "OCR: \(reads), \(why)"
    }

    private func confirmedText(for key: WindowKey, accessibilityHash: Int) -> String? {
        guard let current, current.key == key, current.confirmed,
            current.accessibilityHash == accessibilityHash,
            let entry = memory[key], let text = entry.text, !text.isEmpty,
            let time = pixels.latestPictureTime(
                for: WindowRequest(
                    windowID: key.windowID,
                    place: key.place,
                    notBefore: current.notBefore
                )
            ), time >= entry.pictureTime
        else { return nil }
        return text
    }

    private func schedule(key: WindowKey, accessibilityHash: Int, at: Date) -> Job? {
        if current?.key != key || current?.accessibilityHash != accessibilityHash {
            cancelJob()
            let previousHash =
                current?.key == key ? current?.accessibilityHash : memory[key]?.accessibilityHash
            let changed = previousHash != nil && previousHash != accessibilityHash
            if changed || key.emptyDocument { memory[key]?.text = nil }
            if key.emptyDocument { memory[key]?.fingerprint = nil }
            current = Current(
                key: key,
                accessibilityHash: accessibilityHash,
                notBefore: changed || key.emptyDocument ? at : (lastTickAt ?? .distantPast)
            )
        }
        lastTickAt = at
        counts.wanted += 1
        guard job == nil, let notBefore = current?.notBefore else { return nil }
        let remembered = memory[key]
        if let remembered, at.timeIntervalSince(remembered.lastStart) < policy.interval {
            return nil
        }
        let request = WindowRequest(windowID: key.windowID, place: key.place, notBefore: notBefore)
        let selected: Date?
        if key.emptyDocument, let frames = pixels as? RecentFrames, frames.verification != nil {
            selected = frames.browserPictureTime(for: request)
        } else {
            selected = pixels.latestPictureTime(for: request)
        }
        guard let pictureTime = selected else {
            counts.noFrame += 1
            return nil
        }
        guard pictureTime > remembered?.pictureTime ?? .distantPast else { return nil }
        var next = remembered ?? Memory(lastStart: at)
        next.lastStart = at
        next.accessibilityHash = accessibilityHash
        remember(next, for: key)
        let job = Job(key: key, request: request, pictureTime: pictureTime)
        self.job = job
        if key.emptyDocument { browserCounts?.record(.scheduled) }
        counts.started += 1
        return job
    }

    private func perform(_ job: Job) {
        guard !job.cancel.isCancelled, let picture = pixels.picture(for: job.request),
            picture.capturedAt == job.pictureTime,
            pixels.frontWindowID(for: job.key.place) == job.key.windowID
        else {
            finish(job, job.cancel.isCancelled ? .cancelled : .noPicture)
            return
        }
        let fingerprint = PictureFingerprint(picture.image)
        let previous = lock.withLock { memory[job.key]?.fingerprint }
        if let fingerprint, fingerprint == previous {
            finish(job, .samePicture(picture.capturedAt))
            return
        }
        do {
            let text = try recognizer.recognize(picture.image, cancel: job.cancel)
            finish(job, .recognized(text, fingerprint, picture.capturedAt))
        } catch {
            finish(job, job.cancel.isCancelled ? .cancelled : .failed(picture.capturedAt))
        }
    }

    private func finish(_ job: Job, _ outcome: Outcome) {
        lock.withLock {
            guard self.job === job, !job.cancel.isCancelled else {
                counts.cancelled += 1
                return
            }
            self.job = nil
            var entry = memory[job.key] ?? Memory(lastStart: now())
            switch outcome {
            case .noPicture:
                counts.noFrame += 1
                return
            case .cancelled:
                counts.cancelled += 1
                return
            case .failed(let pictureTime):
                counts.failed += 1
                entry.pictureTime = max(entry.pictureTime, pictureTime)
            case .samePicture(let pictureTime):
                counts.samePicture += 1
                entry.pictureTime = max(entry.pictureTime, pictureTime)
                confirm(job.key)
            case .recognized(let text, let fingerprint, let pictureTime):
                counts.recognized += 1
                entry.pictureTime = max(entry.pictureTime, pictureTime)
                entry.fingerprint = fingerprint
                entry.text = text
                confirm(job.key)
            }
            remember(entry, for: job.key)
        }
    }

    private func confirm(_ key: WindowKey) {
        if current?.key == key {
            current?.confirmed = true
        }
    }

    private func remember(_ entry: Memory, for key: WindowKey) {
        memory[key] = entry
        guard memory.count > policy.rememberedWindows,
            let oldest = memory.min(by: { $0.value.lastStart < $1.value.lastStart })?.key
        else { return }
        memory[oldest] = nil
    }

    private func cancelJob() {
        job?.cancel.cancel()
        job = nil
    }
}
