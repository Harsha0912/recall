import CoreGraphics
import Foundation
import RecallCore
@testable import RecallKit
import RecallScreen
import RecallStorage
import Testing

private let place = WindowPlace(
    processID: 42,
    frame: CGRect(x: 0, y: 0, width: 800, height: 600),
    title: "Board"
)

private func shade(_ gray: CGFloat) -> CGImage {
    let context = CGContext(
        data: nil,
        width: 64,
        height: 64,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceGray(),
        bitmapInfo: CGImageAlphaInfo.none.rawValue
    )
    context?.setFillColor(gray: gray, alpha: 1)
    context?.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
    // swift-format-ignore: NeverForceUnwrap
    return context!.makeImage()!
}

private final class FakePixels: WindowPixelSource, @unchecked Sendable {
    private let lock = NSLock()
    private var frontID: UInt32? = 9
    private var time: Date?
    private var image = shade(1)
    private var asked: [WindowRequest] = []

    func switchFront(to id: UInt32?) {
        lock.withLock { frontID = id }
    }

    func frontWindowID(for place: WindowPlace) -> UInt32? {
        lock.withLock { frontID }
    }

    func show(_ image: CGImage, at seconds: TimeInterval) {
        lock.withLock {
            self.image = image
            time = Date(timeIntervalSince1970: seconds)
        }
    }

    func clear() {
        lock.withLock { time = nil }
    }

    var requests: [WindowRequest] { lock.withLock { asked } }

    func latestPictureTime(for request: WindowRequest) -> Date? {
        lock.withLock {
            asked.append(request)
            return time.flatMap { $0 > request.notBefore ? $0 : nil }
        }
    }

    func picture(for request: WindowRequest) -> WindowPicture? {
        lock.withLock {
            guard let time, time > request.notBefore else { return nil }
            return WindowPicture(image: image, capturedAt: time)
        }
    }
}

private final class FakeRecognizer: TextRecognizing, @unchecked Sendable {
    private let lock = NSLock()
    private var reply: String
    private var count = 0
    private var hook: (@Sendable () -> Void)?

    init(_ reply: String = "Quarterly plan for the garden club") {
        self.reply = reply
    }

    var calls: Int { lock.withLock { count } }

    func respond(with text: String) {
        lock.withLock { reply = text }
    }

    func whileReading(_ hook: @escaping @Sendable () -> Void) {
        lock.withLock { self.hook = hook }
    }

    func recognize(_ image: CGImage, cancel: RecognitionCancel) throws -> String {
        let (text, hook) = lock.withLock {
            count += 1
            defer { self.hook = nil }
            return (reply, self.hook)
        }
        hook?()
        if cancel.isCancelled { throw CancellationError() }
        return text
    }
}

private final class Jobs: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [@Sendable () -> Void] = []
    let holds: Bool

    init(holds: Bool = false) {
        self.holds = holds
    }

    func run(_ job: @escaping @Sendable () -> Void) {
        guard holds else {
            job()
            return
        }
        lock.withLock { waiting.append(job) }
    }

    func runAll() {
        let all = lock.withLock {
            defer { waiting = [] }
            return waiting
        }
        all.forEach { $0() }
    }

    var count: Int { lock.withLock { waiting.count } }
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: TimeInterval = 100

    var now: Date { lock.withLock { Date(timeIntervalSince1970: seconds) } }

    func set(_ value: TimeInterval) {
        lock.withLock { seconds = value }
    }
}

private struct Rig {
    let pixels = FakePixels()
    let recognizer: FakeRecognizer
    let jobs: Jobs
    let clock = Clock()
    let ocr: OCRFallback

    init(reply: String = "Quarterly plan for the garden club", holdsJobs: Bool = false) {
        recognizer = FakeRecognizer(reply)
        jobs = Jobs(holds: holdsJobs)
        let jobs = jobs
        let clock = clock
        ocr = OCRFallback(
            pixels: pixels,
            recognizer: recognizer,
            now: { clock.now },
            run: { jobs.run($0) }
        )
    }
}

private func snapshot(
    _ text: String = "",
    bundleID: String = "com.example.board",
    title: String = "Board",
    url: String? = nil,
    isBrowser: Bool? = nil,
    window: WindowPlace? = place
) -> ScreenSnapshot {
    ScreenSnapshot(
        appName: "Board",
        bundleID: bundleID,
        windowTitle: title,
        url: url,
        text: text,
        capturedAt: Date(timeIntervalSince1970: 1_800_000_000),
        isBrowser: isBrowser,
        window: window
    )
}

private func pipeline(
    _ snapshots: [ScreenSnapshot],
    rig: Rig,
    exclusions: ExclusionList = .defaults
) throws -> (CapturePipeline, MomentStore) {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-ocr-tests-\(UUID().uuidString)")
    let store = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()).moments
    let pipeline = CapturePipeline(
        provider: FakeSnapshotProvider(snapshots),
        store: store,
        exclusions: exclusions,
        ocr: rig.ocr
    )
    return (pipeline, store)
}

private func allMoments(_ store: MomentStore) throws -> [Moment] {
    try store.moments(from: .distantPast, to: .distantFuture)
}

@Test func tooShortAccessibilityTextIsReadFromThePictureAndSavedAsOCR() throws {
    let rig = Rig()
    rig.pixels.show(shade(0.5), at: 50)
    let (pipeline, store) = try pipeline([snapshot("OK")], rig: rig)

    let outcome = try pipeline.captureOnce()

    guard case .saved(let moment) = outcome else {
        Issue.record("expected a saved moment, got \(outcome)")
        return
    }
    #expect(moment.source == .ocr)
    #expect(moment.text == "Quarterly plan for the garden club")
    #expect(try allMoments(store).map(\.source) == [.ocr])
    #expect(rig.recognizer.calls == 1)
}

@Test func idleCaptureChecksDelayedOCRBeforeBackingOff() async throws {
    let rig = Rig(holdsJobs: true)
    let ordinary = snapshot("Notes about the spring planting schedule", title: "Notes")
    let (pipeline, store) = try pipeline(
        [snapshot(), snapshot(), snapshot(), ordinary, ordinary],
        rig: rig
    )
    let source = ScreenTextSource(
        pipeline: pipeline,
        interval: 2,
        isTrusted: { true },
        secondsSinceInput: { 60 }
    )
    await source.tick()
    rig.pixels.show(shade(0.5), at: 101)
    rig.clock.set(102)
    let unchanged = await source.tick()
    rig.jobs.runAll()
    #expect(await source.waitAfterCapture(unchanged) == 2)
    await source.tick()
    #expect(try allMoments(store).last?.source == .ocr)
    await source.tick()
    let stable = await source.tick()
    #expect(await source.waitAfterCapture(stable) == 10)
}

@Test func enoughAccessibilityTextIsNeverReadFromPixels() throws {
    let rig = Rig()
    rig.pixels.show(shade(0.5), at: 50)
    let (pipeline, store) = try pipeline(
        [snapshot("Notes about the spring planting schedule")],
        rig: rig
    )

    try pipeline.captureOnce()

    #expect(rig.recognizer.calls == 0)
    #expect(rig.pixels.requests.isEmpty)
    #expect(try allMoments(store).map(\.source) == [.accessibility])
}

@Test func theTooShortRuleCountsLettersNotSpaces() {
    let policy = OCRFallback.Policy()
    #expect(policy.accessibilityTextIsTooShort("a b c d e f g h i j k l m n o p q r s"))
    #expect(!policy.accessibilityTextIsTooShort("abcdefghij klmnopqrst"))
}

private let blocked = ExclusionList(
    bundleIDs: ["com.example.vault"],
    hosts: ["bank.example"],
    privateWindowMarkers: ["Private Browsing"]
)

@Test(arguments: [
    snapshot(bundleID: "com.example.vault"),
    snapshot(
        bundleID: "com.example.browser",
        url: "https://bank.example/accounts",
        isBrowser: true
    ),
    snapshot(bundleID: "com.example.browser", url: nil, isBrowser: true),
    snapshot(
        bundleID: "com.example.browser",
        title: "Board — Private Browsing",
        url: "https://garden.example",
        isBrowser: true
    ),
    snapshot(
        bundleID: "org.torproject.torbrowser",
        url: "https://garden.example",
        isBrowser: true
    ),
])
func aWindowTheTextPathRefusesIsNeverReadFromPixels(refused: ScreenSnapshot) throws {
    let rig = Rig()
    rig.pixels.show(shade(0.5), at: 50)
    let (pipeline, store) = try pipeline([refused], rig: rig, exclusions: blocked)

    let outcome = try pipeline.captureOnce()

    guard case .excluded = outcome else {
        Issue.record("expected the window to be refused, got \(outcome)")
        return
    }
    #expect(rig.pixels.requests.isEmpty)
    #expect(rig.recognizer.calls == 0)
    #expect(try allMoments(store).isEmpty)
}

@Test func recordingPrivateWindowsLetsAPrivateWindowBeRead() throws {
    var allowing = blocked
    allowing.recordsPrivateWindows = true
    let rig = Rig()
    rig.pixels.show(shade(0.5), at: 50)
    let (pipeline, store) = try pipeline(
        [
            snapshot(
                bundleID: "org.torproject.torbrowser",
                title: "Board — Private Browsing",
                url: "https://garden.example",
                isBrowser: true
            )
        ],
        rig: rig,
        exclusions: allowing
    )

    try pipeline.captureOnce()

    #expect(rig.recognizer.calls == 1)
    #expect(try allMoments(store).map(\.source) == [.ocr])
}

@Test func textReadFromPixelsIsRedactedBeforeItIsStored() throws {
    let rig = Rig(reply: "Wifi login password: hunter2 for the guest room")
    rig.pixels.show(shade(0.5), at: 50)
    let (pipeline, store) = try pipeline([snapshot()], rig: rig)

    try pipeline.captureOnce()

    let stored = try #require(try allMoments(store).first)
    #expect(stored.source == .ocr)
    #expect(!stored.text.contains("hunter2"))
    #expect(stored.text.contains("[REDACTED:password]"))
}

@Test func changedAccessibilityTextWinsUntilANewPictureConfirmsOCR() throws {
    let rig = Rig(reply: "Invoice status: Pending")
    rig.pixels.show(shade(0.5), at: 50)
    let (pipeline, store) = try pipeline([snapshot("Pending"), snapshot("Paid")], rig: rig)
    try pipeline.captureOnce()
    #expect(try allMoments(store).first?.source == .ocr)

    rig.clock.set(101)
    try pipeline.captureOnce()
    #expect(try allMoments(store).contains { $0.source == .accessibility && $0.text == "Paid" })

    rig.clock.set(106)
    #expect(rig.ocr.text(for: snapshot("Paid")) == nil)
    rig.pixels.show(shade(0.5), at: 105)
    #expect(rig.ocr.text(for: snapshot("Paid")) == nil)
    #expect(rig.recognizer.calls == 1)

    rig.recognizer.respond(with: "Invoice status: Paid")
    rig.pixels.show(shade(0.2), at: 107)
    rig.clock.set(111)
    #expect(rig.ocr.text(for: snapshot("Paid")) == "Invoice status: Paid")
}

@Test func changedAccessibilityTextCancelsAPendingReadWithoutResettingTheRateLimit() {
    let rig = Rig(holdsJobs: true)
    rig.pixels.show(shade(0.5), at: 50)
    _ = rig.ocr.text(for: snapshot("Pending"))
    rig.clock.set(101)
    rig.pixels.show(shade(0.2), at: 100.5)
    _ = rig.ocr.text(for: snapshot("Paid"))
    rig.jobs.runAll()
    #expect(rig.recognizer.calls == 0)

    rig.clock.set(102)
    rig.pixels.show(shade(0.3), at: 101.5)
    #expect(rig.ocr.text(for: snapshot("Paid")) == nil)
    #expect(rig.jobs.count == 0)
    rig.clock.set(105)
    _ = rig.ocr.text(for: snapshot("Paid"))
    rig.jobs.runAll()
    #expect(rig.ocr.text(for: snapshot("Paid")) == "Quarterly plan for the garden club")
}

@Test func returningToTheSamePictureWithChangedAccessibilityTextDoesNotReviveOldOCR() {
    let rig = Rig(reply: "Invoice status: Pending")
    rig.pixels.show(shade(0.5), at: 50)
    #expect(rig.ocr.text(for: snapshot("Pending")) == "Invoice status: Pending")
    rig.clock.set(101)
    rig.ocr.leaveWindow()
    rig.clock.set(106)
    #expect(rig.ocr.text(for: snapshot("Paid")) == nil)
    rig.clock.set(107)
    rig.pixels.show(shade(0.5), at: 106.5)
    #expect(rig.ocr.text(for: snapshot("Paid")) == nil)
    #expect(rig.recognizer.calls == 1)
}

@Test func anUnchangedPictureIsNotRecognisedTwice() {
    let rig = Rig()
    rig.pixels.show(shade(0.5), at: 50)
    #expect(rig.ocr.text(for: snapshot()) == "Quarterly plan for the garden club")

    rig.clock.set(110)
    rig.pixels.show(shade(0.5), at: 108)
    #expect(rig.ocr.text(for: snapshot()) == "Quarterly plan for the garden club")

    #expect(rig.recognizer.calls == 1)
    #expect(rig.ocr.counted().samePicture == 1)
    #expect(rig.ocr.counted().started == 2)
}

@Test func aWindowIsReadAtMostOnceEveryFiveSeconds() {
    let rig = Rig()
    rig.pixels.show(shade(0.5), at: 50)
    _ = rig.ocr.text(for: snapshot())

    rig.clock.set(102)
    rig.pixels.show(shade(0.2), at: 101)
    _ = rig.ocr.text(for: snapshot())
    rig.clock.set(104.9)
    _ = rig.ocr.text(for: snapshot())
    #expect(rig.recognizer.calls == 1)

    rig.clock.set(105)
    _ = rig.ocr.text(for: snapshot())
    #expect(rig.recognizer.calls == 2)
}

@Test func onlyOneReadRunsAtATime() {
    let rig = Rig(holdsJobs: true)
    rig.pixels.show(shade(0.5), at: 50)
    _ = rig.ocr.text(for: snapshot())
    rig.clock.set(120)
    rig.pixels.show(shade(0.2), at: 119)
    _ = rig.ocr.text(for: snapshot())

    #expect(rig.jobs.count == 1)
    #expect(rig.ocr.counted().started == 1)
}

@Test func aFrontWindowChangeCancelsAWaitingRead() {
    let rig = Rig(holdsJobs: true)
    rig.pixels.show(shade(0.5), at: 50)
    #expect(rig.ocr.text(for: snapshot()) == nil)

    let other = WindowPlace(processID: 43, frame: place.frame, title: "Mail")
    _ = rig.ocr.text(for: snapshot(bundleID: "com.example.mail", title: "Mail", window: other))
    rig.jobs.runAll()

    #expect(rig.recognizer.calls == 0)
    #expect(rig.ocr.counted().cancelled == 1)
}

@Test func aResultFinishedAfterTheWindowChangedIsDropped() {
    let rig = Rig()
    rig.pixels.show(shade(0.5), at: 50)
    let other = WindowPlace(processID: 43, frame: place.frame, title: "Mail")
    let mail = snapshot(bundleID: "com.example.mail", title: "Mail", window: other)
    let ocr = rig.ocr
    rig.recognizer.whileReading { _ = ocr.text(for: mail) }

    #expect(rig.ocr.text(for: snapshot()) == nil)
    #expect(rig.ocr.counted().recognized == 0)
    #expect(rig.ocr.counted().cancelled == 1)

    rig.clock.set(101)
    rig.pixels.clear()
    #expect(rig.ocr.text(for: snapshot()) == nil)
}

@Test(arguments: [true, false])
func sameTitleWindowsAtDifferentPositionsDoNotShareOCR(switchDuringRead: Bool) {
    let rig = Rig(reply: "First board")
    let ocr = rig.ocr
    let second = snapshot(
        window: WindowPlace(
            processID: place.processID,
            frame: place.frame.offsetBy(dx: 900, dy: 0),
            title: place.title
        )
    )
    rig.pixels.show(shade(0.5), at: 99)
    if switchDuringRead {
        rig.recognizer.whileReading { _ = ocr.text(for: second) }
        #expect(ocr.text(for: snapshot()) == nil)
    } else {
        #expect(ocr.text(for: snapshot()) == "First board")
    }

    #expect(ocr.text(for: second) == nil)
    rig.clock.set(102)
    rig.pixels.show(shade(0.2), at: 101)
    rig.recognizer.respond(with: "Second board")
    #expect(ocr.text(for: second) == "Second board")
}

@Test func identicalWindowsWithDifferentIDsNeverShareOCR() {
    let rig = Rig(reply: "First board")
    let pixels = rig.pixels
    pixels.show(shade(0.5), at: 99)
    rig.recognizer.whileReading { pixels.switchFront(to: 10) }
    #expect(rig.ocr.text(for: snapshot()) == nil)
    #expect(rig.ocr.text(for: snapshot()) == nil)

    rig.clock.set(102)
    pixels.show(shade(0.2), at: 101)
    rig.recognizer.respond(with: "Second board")
    #expect(rig.ocr.text(for: snapshot()) == "Second board")
    pixels.switchFront(to: 9)
    #expect(rig.ocr.text(for: snapshot()) == nil)
}

@Test func ambiguousFrontWindowBlocksQueuedRecognitionAndCachedText() {
    let rig = Rig(holdsJobs: true)
    rig.pixels.show(shade(0.5), at: 99)
    #expect(rig.ocr.text(for: snapshot()) == nil)
    rig.pixels.switchFront(to: nil)
    rig.jobs.runAll()
    #expect(rig.recognizer.calls == 0)

    rig.clock.set(106)
    rig.pixels.switchFront(to: 9)
    rig.pixels.show(shade(0.2), at: 105)
    #expect(rig.ocr.text(for: snapshot()) == nil)
    rig.jobs.runAll()
    #expect(rig.ocr.text(for: snapshot()) != nil)
    rig.pixels.switchFront(to: nil)
    #expect(rig.ocr.text(for: snapshot()) == nil)
}

@Test func leavingForAnExcludedWindowCancelsTheRead() throws {
    let rig = Rig(holdsJobs: true)
    rig.pixels.show(shade(0.5), at: 50)
    let (pipeline, store) = try pipeline(
        [snapshot(), snapshot(bundleID: "com.example.vault")],
        rig: rig,
        exclusions: blocked
    )
    try pipeline.captureOnce()
    try pipeline.captureOnce()
    rig.jobs.runAll()

    #expect(rig.recognizer.calls == 0)
    #expect(try allMoments(store).allSatisfy { $0.source == .accessibility })
}

@Test func noReleasedFrameOfTheWindowMeansNoRead() throws {
    let rig = Rig()
    let (pipeline, store) = try pipeline([snapshot("OK")], rig: rig)

    try pipeline.captureOnce()

    #expect(rig.recognizer.calls == 0)
    #expect(try allMoments(store).map(\.source) == [.accessibility])
    #expect(rig.ocr.statusNote() == "OCR: 0 reads, no recorded frame of the window yet")
}

@Test func theVisualRecordOffMeansNoRead() throws {
    let rig = Rig()
    rig.pixels.show(shade(0.5), at: 50)
    let (pipeline, store) = try pipeline([snapshot("OK")], rig: rig)
    pipeline.readsPixels = false

    try pipeline.captureOnce()

    #expect(rig.pixels.requests.isEmpty)
    #expect(rig.recognizer.calls == 0)
    #expect(try allMoments(store).map(\.source) == [.accessibility])
}

@Test func theScreenTextSourceStopsReadingWhenTheVisualRecordIsSwitchedOff() async throws {
    let rig = Rig()
    rig.pixels.show(shade(0.5), at: 50)
    let (pipeline, _) = try pipeline([snapshot("OK"), snapshot("OK")], rig: rig)
    let source = ScreenTextSource(pipeline: pipeline, interval: 60, isTrusted: { true })

    await source.apply(RecordingState(visualRecordEnabled: false))
    await source.tick()

    #expect(rig.recognizer.calls == 0)
    #expect(await source.statusDetails() == ["OCR: off while the visual record is off or paused"])
}

@Test func pausedOrAwayNeverReads() async throws {
    let rig = Rig()
    rig.pixels.show(shade(0.5), at: 50)
    let away = Flag()
    let (pipeline, store) = try pipeline([snapshot("OK"), snapshot("OK")], rig: rig)
    let source = ScreenTextSource(
        pipeline: pipeline,
        interval: 60,
        isTrusted: { true },
        isAway: { away.value }
    )

    away.set(true)
    await source.tick()
    away.set(false)
    await source.apply(RecordingState(paused: true))
    await source.tick()

    #expect(rig.pixels.requests.isEmpty)
    #expect(rig.recognizer.calls == 0)
    #expect(try allMoments(store).isEmpty)
}

@Test func goingAwayDropsAReadInProgressAndItsText() async throws {
    let rig = Rig(holdsJobs: true)
    rig.pixels.show(shade(0.5), at: 50)
    let away = Flag()
    let (pipeline, store) = try pipeline([snapshot("OK"), snapshot("OK")], rig: rig)
    let source = ScreenTextSource(
        pipeline: pipeline,
        interval: 60,
        isTrusted: { true },
        isAway: { away.value }
    )

    await source.tick()
    away.set(true)
    await source.tick()
    rig.jobs.runAll()

    #expect(rig.recognizer.calls == 0)
    #expect(try allMoments(store).allSatisfy { $0.source == .accessibility })
}

@Test func discardingScreenTextRejectsCachedPixelsUntilANewerFrameArrives() async throws {
    let rig = Rig()
    rig.pixels.show(shade(0.5), at: 50)
    let (pipeline, store) = try pipeline([snapshot("OK"), snapshot("OK")], rig: rig)
    let source = ScreenTextSource(pipeline: pipeline, interval: 60, isTrusted: { true })

    await source.discardBuffered()
    await source.tick()

    #expect(rig.recognizer.calls == 0)
    #expect(rig.pixels.requests.last?.notBefore == rig.clock.now)
    #expect(try allMoments(store).map(\.source) == [.accessibility])

    rig.clock.set(101)
    rig.pixels.show(shade(0.2), at: 100.5)
    await source.tick()

    #expect(rig.recognizer.calls == 1)
    #expect(try allMoments(store).contains { $0.source == .ocr })
}

@Test func theStatusSaysHowManyReadsHappened() async throws {
    let rig = Rig()
    let (pipeline, _) = try pipeline([snapshot("OK")], rig: rig)
    let source = ScreenTextSource(pipeline: pipeline, interval: 60, isTrusted: { true })
    #expect(
        await source.statusDetails() == ["OCR: 0 reads, no eligible window yet"]
    )

    rig.pixels.show(shade(0.5), at: 50)
    await source.tick()
    #expect(await source.statusDetails() == ["OCR: 1 read, 1 moment saved"])
}

@Test func withoutAVisualRecordTheStatusSaysOCRIsOff() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-ocr-tests-\(UUID().uuidString)")
    let store = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()).moments
    let pipeline = CapturePipeline(
        provider: FakeSnapshotProvider([]),
        store: store,
        exclusions: .defaults
    )
    let source = ScreenTextSource(pipeline: pipeline, interval: 60, isTrusted: { true })
    #expect(await source.statusDetails() == ["OCR: off, the visual record is off"])
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false

    var value: Bool { lock.withLock { on } }

    func set(_ value: Bool) {
        lock.withLock { on = value }
    }
}

@Test func ocrMasksAnEncodedPasswordInAnAddressBarBeforeIndexing() throws {
    let url = "https://example.com/s?q=password%3A+sunflower789"
    let rig = Rig(reply: "Search page\n\(url)\nResults")
    rig.pixels.show(shade(0.5), at: 50)
    let (pipeline, store) = try pipeline(
        [snapshot(url: url, isBrowser: true)],
        rig: rig
    )

    try pipeline.captureOnce()

    let stored = try #require(try allMoments(store).first)
    #expect(stored.source == .ocr)
    #expect(stored.text.contains("[REDACTED:password]"))
    #expect(!stored.text.contains("sunflower789"))
    #expect(stored.url?.contains("sunflower789") == false)
    #expect(try store.search("sunflower789", limit: 1).isEmpty)
}

@Test func ocrPreservesHarmlessEscapesAndArithmetic() throws {
    let text = "Travel guide\nhttps://example.com/tea%20time\n2+2 = 4"
    let rig = Rig(reply: text)
    rig.pixels.show(shade(0.5), at: 50)
    let (pipeline, store) = try pipeline([snapshot()], rig: rig)
    try pipeline.captureOnce()
    #expect(try allMoments(store).first?.text == text)
}
