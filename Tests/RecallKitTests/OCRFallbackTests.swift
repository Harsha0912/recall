import CoreGraphics
import Foundation
import RecallCore
import RecallKit
import RecallScreen
import RecallStorage
import Testing

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_800_000_000)

    var now: Date { lock.withLock { current } }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}

final class FakePixels: WindowPixelSource, @unchecked Sendable {
    private let lock = NSLock()
    private var pictureTime: Date?
    private var image: CGImage?
    private(set) var asks = 0
    private(set) var lastRequest: WindowRequest?

    func show(_ image: CGImage?, at time: Date?) {
        lock.withLock {
            self.image = image
            pictureTime = time
        }
    }

    var askCount: Int { lock.withLock { asks } }

    func latestPictureTime(for request: WindowRequest) -> Date? {
        lock.withLock {
            asks += 1
            lastRequest = request
            return pictureTime
        }
    }

    func picture(for request: WindowRequest) -> WindowPicture? {
        lock.withLock {
            guard let image, let pictureTime else { return nil }
            return WindowPicture(image: image, capturedAt: pictureTime, pixelsPerPoint: 1)
        }
    }
}

final class FakeRecognizer: TextRecognizing, @unchecked Sendable {
    private let lock = NSLock()
    private var reply: String
    private var count = 0
    private var cancels: [RecognitionCancel] = []

    init(_ reply: String = "") {
        self.reply = reply
    }

    func answer(_ text: String) {
        lock.withLock { reply = text }
    }

    var calls: Int { lock.withLock { count } }

    var lastCancel: RecognitionCancel? { lock.withLock { cancels.last } }

    func recognize(_ image: CGImage, cancel: RecognitionCancel) throws -> String {
        lock.withLock {
            count += 1
            cancels.append(cancel)
            return reply
        }
    }
}

final class ManualRunner: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [@Sendable () -> Void] = []

    func add(_ work: @escaping @Sendable () -> Void) {
        lock.withLock { waiting.append(work) }
    }

    var pending: Int { lock.withLock { waiting.count } }

    func runAll() {
        let work = lock.withLock {
            defer { waiting = [] }
            return waiting
        }
        work.forEach { $0() }
    }
}

func grayImage(_ level: CGFloat, width: Int = 64, height: Int = 48) -> CGImage {
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceGray(),
        bitmapInfo: CGImageAlphaInfo.none.rawValue
    )
    context?.setFillColor(gray: level, alpha: 1)
    context?.fill(CGRect(x: 0, y: 0, width: width, height: height))
    // swift-format-ignore: NeverForceUnwrap
    return context!.makeImage()!
}

func windowSnapshot(
    _ text: String = "",
    app: String = "Game",
    bundleID: String = "com.example.game",
    title: String = "Level 3",
    url: String? = nil,
    processID: Int32 = 42,
    at date: Date = Date(timeIntervalSince1970: 1_800_000_000)
) -> ScreenSnapshot {
    ScreenSnapshot(
        appName: app,
        bundleID: bundleID,
        windowTitle: title,
        url: url,
        text: text,
        capturedAt: date,
        window: WindowPlace(
            processID: processID,
            frame: CGRect(x: 0, y: 0, width: 800, height: 600)
        )
    )
}

struct OCRRig {
    let clock = TestClock()
    let pixels = FakePixels()
    let recognizer: FakeRecognizer
    let runner = ManualRunner()
    let power = PowerFlag()
    let fallback: OCRFallback

    init(reply: String = "made up words on a canvas", inline: Bool = true) {
        recognizer = FakeRecognizer(reply)
        let clock = clock
        let runner = runner
        let power = power
        fallback = OCRFallback(
            pixels: pixels,
            recognizer: recognizer,
            now: { clock.now },
            powerSaving: { power.isOn },
            run: { work in inline ? work() : runner.add(work) }
        )
    }
}

final class PowerFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false

    var isOn: Bool {
        get { lock.withLock { on } }
        set { lock.withLock { on = newValue } }
    }
}

@Test func almostNoAccessibilityTextMeansFewerThanTwentyLetters() {
    let policy = OCRFallback.Policy()
    #expect(policy.accessibilityTextIsTooShort(""))
    #expect(policy.accessibilityTextIsTooShort("   \n\t  "))
    #expect(policy.accessibilityTextIsTooShort(String(repeating: "a", count: 19)))
    #expect(policy.accessibilityTextIsTooShort("Close Minimize Zoom"))
    #expect(policy.accessibilityTextIsTooShort(String(repeating: "a b ", count: 9) + "c"))
    #expect(!policy.accessibilityTextIsTooShort(String(repeating: "a", count: 20)))
    #expect(!policy.accessibilityTextIsTooShort("The quick brown fox jumps"))
}

@Test func enoughAccessibilityTextNeverLooksAtPixels() {
    let rig = OCRRig()
    rig.pixels.show(grayImage(0.2), at: rig.clock.now)

    let text = rig.fallback.text(for: windowSnapshot("The quick brown fox jumps over the dog"))

    #expect(text == nil)
    #expect(rig.pixels.askCount == 0)
    #expect(rig.recognizer.calls == 0)
}

@Test func aWindowWithoutAPlaceIsNeverRead() {
    let rig = OCRRig()
    rig.pixels.show(grayImage(0.2), at: rig.clock.now)
    var snapshot = windowSnapshot()
    snapshot.window = nil

    #expect(rig.fallback.text(for: snapshot) == nil)
    #expect(rig.pixels.askCount == 0)
}

@Test func aSilentWindowIsReadFromItsPixels() {
    let rig = OCRRig()
    rig.pixels.show(grayImage(0.2), at: rig.clock.now)

    let text = rig.fallback.text(for: windowSnapshot("Play"))

    #expect(text == "made up words on a canvas")
    #expect(rig.recognizer.calls == 1)
    #expect(rig.pixels.lastRequest?.windowTitle == "Level 3")
    #expect(rig.pixels.lastRequest?.place.processID == 42)
}

@Test func theSamePictureIsNeverReadTwice() {
    let rig = OCRRig()
    let start = rig.clock.now
    rig.pixels.show(grayImage(0.2), at: start)
    _ = rig.fallback.text(for: windowSnapshot())

    rig.clock.advance(30)
    #expect(rig.fallback.text(for: windowSnapshot()) == "made up words on a canvas")
    #expect(rig.recognizer.calls == 1)

    rig.pixels.show(grayImage(0.2), at: start.addingTimeInterval(20))
    rig.recognizer.answer("something else")
    #expect(rig.fallback.text(for: windowSnapshot()) == "made up words on a canvas")
    #expect(rig.recognizer.calls == 1)
    #expect(rig.fallback.counted().samePicture == 1)

    rig.clock.advance(30)
    rig.pixels.show(grayImage(0.8), at: start.addingTimeInterval(50))
    #expect(rig.fallback.text(for: windowSnapshot()) == "something else")
    #expect(rig.recognizer.calls == 2)
}

@Test func aWindowIsReadAtMostOnceEveryFiveSeconds() {
    let rig = OCRRig()
    let start = rig.clock.now
    rig.pixels.show(grayImage(0.1), at: start)
    _ = rig.fallback.text(for: windowSnapshot())
    #expect(rig.recognizer.calls == 1)

    for step in 1...4 {
        rig.clock.advance(1)
        rig.pixels.show(grayImage(0.1 + 0.1 * CGFloat(step)), at: rig.clock.now)
        _ = rig.fallback.text(for: windowSnapshot())
    }
    #expect(rig.recognizer.calls == 1)

    rig.clock.advance(1)
    rig.pixels.show(grayImage(0.9), at: rig.clock.now)
    _ = rig.fallback.text(for: windowSnapshot())
    #expect(rig.recognizer.calls == 2)
}

@Test func changingWindowCancelsTheReadAndDropsItsText() {
    let rig = OCRRig(inline: false)
    rig.pixels.show(grayImage(0.3), at: rig.clock.now)
    #expect(rig.fallback.text(for: windowSnapshot(title: "First")) == nil)
    #expect(rig.runner.pending == 1)

    rig.clock.advance(2)
    _ = rig.fallback.text(for: windowSnapshot("A long enough page of real text", title: "Second"))
    rig.runner.runAll()

    #expect(rig.recognizer.calls == 0)
    #expect(rig.fallback.counted().cancelled == 1)
    #expect(rig.fallback.counted().recognized == 0)
    #expect(rig.fallback.text(for: windowSnapshot(title: "First")) == nil)
}

@Test func cancelStopsAVisionRequestInFlight() {
    let cancel = RecognitionCancel()
    let stopped = PowerFlag()
    cancel.onCancel { stopped.isOn = true }
    cancel.cancel()
    #expect(stopped.isOn)
    #expect(cancel.isCancelled)

    let late = PowerFlag()
    cancel.onCancel { late.isOn = true }
    #expect(late.isOn)
}

@Test func lowPowerReadsNothing() {
    let rig = OCRRig()
    rig.power.isOn = true
    rig.pixels.show(grayImage(0.2), at: rig.clock.now)

    #expect(rig.fallback.text(for: windowSnapshot()) == nil)
    #expect(rig.recognizer.calls == 0)
}

@Test func comingBackToAWindowWaitsForAFreshLook() {
    let rig = OCRRig()
    rig.pixels.show(grayImage(0.2), at: rig.clock.now)
    #expect(rig.fallback.text(for: windowSnapshot(title: "A")) != nil)

    rig.clock.advance(1)
    _ = rig.fallback.text(for: windowSnapshot(title: "B"))
    rig.clock.advance(1)
    #expect(rig.fallback.text(for: windowSnapshot(title: "A")) == nil)

    rig.clock.advance(5)
    rig.pixels.show(grayImage(0.2), at: rig.clock.now)
    #expect(rig.fallback.text(for: windowSnapshot(title: "A")) == "made up words on a canvas")
    #expect(rig.fallback.counted().samePicture == 1)
}

@Test func resetForgetsWhatWasRead() {
    let rig = OCRRig(inline: false)
    rig.pixels.show(grayImage(0.2), at: rig.clock.now)
    #expect(rig.fallback.text(for: windowSnapshot()) == nil)
    rig.runner.runAll()
    #expect(rig.fallback.text(for: windowSnapshot()) != nil)

    rig.fallback.reset()
    #expect(rig.fallback.text(for: windowSnapshot()) == nil)
    #expect(rig.runner.pending == 1)
}

func ocrPipeline(
    _ snapshots: [ScreenSnapshot],
    rig: OCRRig,
    exclusions: ExclusionList = .defaults
) throws -> (CapturePipeline, MomentStore) {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-ocr-tests-\(UUID().uuidString)")
    let store = try MomentStore.open(in: folder, keyStore: InMemoryKeyStore())
    let pipeline = CapturePipeline(
        provider: FakeSnapshotProvider(snapshots),
        store: store,
        exclusions: exclusions,
        ocr: rig.fallback
    )
    return (pipeline, store)
}

@Test func ocrTextIsSavedMarkedAndSearchable() throws {
    let rig = OCRRig(reply: "Quarterly zeppelin forecast")
    rig.pixels.show(grayImage(0.2), at: rig.clock.now)
    let (pipeline, store) = try ocrPipeline([windowSnapshot()], rig: rig)

    let outcome = try pipeline.captureOnce()

    guard case .saved(let moment) = outcome else {
        Issue.record("expected a saved moment, got \(outcome)")
        return
    }
    #expect(moment.source == .ocr)
    let hit = try #require(try store.search("zeppelin").first)
    #expect(hit.moment.source == .ocr)
    #expect(hit.moment.windowTitle == "Level 3")
    #expect(try store.count(source: .ocr) == 1)
    #expect(try store.count(source: .accessibility) == 0)
}

@Test func ocrTextIsRedactedBeforeItIsStored() throws {
    let card = ["4242", "4242", "4242", "4242"].joined(separator: " ")
    let rig = OCRRig(reply: "Billing page\npassword: hunter2\ncard \(card)")
    rig.pixels.show(grayImage(0.2), at: rig.clock.now)
    let (pipeline, store) = try ocrPipeline([windowSnapshot()], rig: rig)

    try pipeline.captureOnce()

    let stored = try #require(try store.search("billing").first?.moment)
    #expect(stored.source == .ocr)
    #expect(!stored.text.contains("hunter2"))
    #expect(!stored.text.contains("4242"))
    #expect(stored.text.contains("[REDACTED:password]"))
    #expect(stored.text.contains("[REDACTED:card]"))
}

@Test func aTitleOnlyMomentGrowsIntoItsOCRText() throws {
    let rig = OCRRig(reply: "Quarterly zeppelin forecast", inline: false)
    rig.pixels.show(grayImage(0.2), at: rig.clock.now)
    let first = windowSnapshot()
    let second = windowSnapshot(at: first.capturedAt.addingTimeInterval(2))
    let (pipeline, store) = try ocrPipeline([first, second], rig: rig)

    guard case .saved(let titleOnly) = try pipeline.captureOnce() else {
        Issue.record("expected the title-only moment first")
        return
    }
    #expect(titleOnly.source == .accessibility)
    rig.runner.runAll()
    guard case .updated(let grown) = try pipeline.captureOnce() else {
        Issue.record("expected the OCR text to update the moment")
        return
    }
    #expect(grown.id == titleOnly.id)
    #expect(grown.source == .ocr)
    #expect(try store.count() == 1)
    #expect(try store.count(source: .ocr) == 1)
}

private func refusesOCR(
    _ snapshot: ScreenSnapshot,
    exclusions: ExclusionList = .defaults
) throws -> CaptureOutcome {
    let rig = OCRRig(reply: "should never be read")
    rig.pixels.show(grayImage(0.2), at: rig.clock.now)
    let (pipeline, store) = try ocrPipeline([snapshot], rig: rig, exclusions: exclusions)
    let outcome = try pipeline.captureOnce()
    #expect(rig.pixels.askCount == 0)
    #expect(rig.recognizer.calls == 0)
    #expect(try store.count() == 0)
    return outcome
}

@Test func anExcludedAppIsNeverReadFromPixels() throws {
    let outcome = try refusesOCR(
        windowSnapshot(app: "1Password", bundleID: "com.1password.1password", title: "Vault")
    )
    #expect(outcome == .excluded(.blockedApp(bundleID: "com.1password.1password")))
}

@Test func aPrivateWindowIsNeverReadFromPixels() throws {
    let outcome = try refusesOCR(
        windowSnapshot(
            app: "Safari",
            bundleID: "com.apple.Safari",
            title: "Private Browsing",
            url: "https://example.com"
        )
    )
    guard case .excluded = outcome else {
        Issue.record("expected an exclusion, got \(outcome)")
        return
    }
}

@Test func aBlockedSiteIsNeverReadFromPixels() throws {
    var exclusions = ExclusionList.defaults
    exclusions.hosts.append("canvas.example.com")
    let outcome = try refusesOCR(
        windowSnapshot(
            app: "Safari",
            bundleID: "com.apple.Safari",
            title: "Board",
            url: "https://canvas.example.com/board"
        ),
        exclusions: exclusions
    )
    guard case .excluded = outcome else {
        Issue.record("expected an exclusion, got \(outcome)")
        return
    }
}

@Test func aBrowserPageWithoutAnAddressIsNeverReadFromPixels() throws {
    let outcome = try refusesOCR(
        windowSnapshot(app: "Safari", bundleID: "com.apple.Safari", title: "Board")
    )
    #expect(outcome == .excluded(.browserURLUnavailable))
}

private func screenSource(_ rig: OCRRig) throws -> ScreenTextSource {
    let (pipeline, _) = try ocrPipeline(
        (0..<5).map { windowSnapshot(at: Date(timeIntervalSince1970: 1_800_000_000 + Double($0))) },
        rig: rig
    )
    return ScreenTextSource(
        pipeline: pipeline,
        interval: 2,
        isTrusted: { true },
        ocrPolicy: .on
    )
}

@Test func pausedAwayAndTextOnlyStatesReadNothing() async throws {
    for state in [
        RecordingState(paused: true),
        RecordingState(visualRecordEnabled: false),
        { () -> RecordingState in
            var away = RecordingState()
            away.isAway = true
            return away
        }(),
    ] {
        let rig = OCRRig(reply: "should never be read")
        rig.pixels.show(grayImage(0.2), at: rig.clock.now)
        let source = try screenSource(rig)
        await source.apply(state)
        await source.tick()
        #expect(rig.recognizer.calls == 0, "\(state)")
        #expect(await source.ocrMomentCount() == 0)
    }
}

@Test func pausingForgetsWhatOCRAlreadyRead() async throws {
    let rig = OCRRig(reply: "made up words")
    rig.pixels.show(grayImage(0.2), at: rig.clock.now)
    let source = try screenSource(rig)
    await source.apply(RecordingState())
    await source.tick()
    #expect(await source.ocrMomentCount() == 1)

    await source.apply(RecordingState(paused: true))
    await source.apply(RecordingState())
    rig.clock.advance(1)
    let report = await source.tick()

    guard case .captured = report else {
        Issue.record("expected a capture, got \(report)")
        return
    }
    #expect(rig.recognizer.calls == 2)
}

@Test func statusSaysWhetherOCRIsOnAndCountsItsMoments() async throws {
    let rig = OCRRig(reply: "made up words")
    rig.pixels.show(grayImage(0.2), at: rig.clock.now)
    let source = try screenSource(rig)
    try await source.start()
    await source.stop()
    await source.apply(RecordingState())
    await source.tick()

    #expect(await source.statusDetails() == ["OCR fallback: on, 1 moments read from pixels"])

    await source.apply(RecordingState(visualRecordEnabled: false))
    #expect(
        await source.statusDetails() == [
            "OCR fallback: off while the visual record is paused or off, 1 moments read from pixels"
        ]
    )
}

@Test func configShowSaysWhetherOCRFallbackIsOn() {
    var config = RecallConfig()
    #expect(ConfigSummary.lines(config: config, hardware: .heavy).contains("OCR fallback:  on"))
    config.visualRecord.ocrFallback = false
    #expect(
        ConfigSummary.lines(config: config, hardware: .heavy).contains(
            "OCR fallback:  off (visualRecord.ocrFallback is false in config.json)"
        )
    )
}
