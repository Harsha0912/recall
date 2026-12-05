import CoreGraphics
import Foundation
import RecallCore
import Testing

@testable import RecallScreen

enum VisionCheck {
    static let failure: String? = {
        guard let image = TextPicture.image(["probe"], width: 240, height: 90, fontSize: 36) else {
            return "could not draw the probe picture"
        }
        do {
            _ = try OCRSettings.recognizer.recognize(image, cancel: RecognitionCancel())
            return nil
        } catch {
            print("Vision text recognition is unavailable on this machine: \(error)")
            return "\(error)"
        }
    }()

    static var unavailable: Bool { failure != nil }
}

func tidy(_ text: String) -> String {
    text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

@Test(
    .disabled(
        if: VisionCheck.unavailable,
        "Vision text recognition threw on this machine; the probe printed the error"
    )
)
func visionReadsTextRenderedOffscreen() throws {
    let image = try #require(
        TextPicture.image(
            ["Invoice number 4417 for Harbor Supplies", "Delivery window Tuesday morning"],
            width: 1_400,
            height: 260,
            fontSize: 30
        )
    )

    let text = tidy(try OCRSettings.recognizer.recognize(image, cancel: RecognitionCancel()))

    #expect(text.contains("invoice number 4417"), "read: \(text)")
    #expect(text.contains("harbor supplies"), "read: \(text)")
    #expect(text.contains("tuesday morning"), "read: \(text)")
}

private let display = CGRect(x: 0, y: 0, width: 800, height: 500)

private func displayFrame(
    inside: [String],
    outside: [String] = [],
    at seconds: TimeInterval = 10
) throws -> ScreenFrame {
    let buffer = try #require(
        PixelBuffers.make(width: 1_600, height: 1_000) { context in
            TextPicture.draw(
                outside,
                fontSize: 26,
                origin: CGPoint(x: 20, y: 20),
                in: context,
                height: 1_000
            )
            TextPicture.draw(
                inside,
                fontSize: 26,
                origin: CGPoint(x: 820, y: 520),
                in: context,
                height: 1_000
            )
        }
    )
    return ScreenFrame(pixelBuffer: buffer, capturedAt: moment(seconds), displayID: 1)
}

private func request(
    processID: Int32 = 7,
    title: String = "Canvas",
    notBefore: TimeInterval = 0
) -> WindowRequest {
    WindowRequest(
        place: WindowPlace(
            processID: processID,
            frame: CGRect(x: 400, y: 250, width: 400, height: 250)
        ),
        windowTitle: title,
        notBefore: moment(notBefore)
    )
}

@Test(
    .disabled(
        if: VisionCheck.unavailable,
        "Vision text recognition threw on this machine; the probe printed the error"
    )
)
func visionReadsOnlyTheFocusedWindowOfAFrame() throws {
    let frames = RecentFrames(pixelsPerPoint: OCRSettings.pixelsPerPoint) { _ in display }
    frames.keep(
        try displayFrame(
            inside: ["Quarterly harbor report", "Pelican shipment delayed"],
            outside: ["Marmalade outside window"]
        ),
        processID: 7,
        windowTitle: "Canvas"
    )
    let picture = try #require(frames.picture(for: request()))

    let text = tidy(
        try OCRSettings.recognizer.recognize(picture.image, cancel: RecognitionCancel())
    )

    #expect(text.contains("harbor report"), "read: \(text)")
    #expect(text.contains("pelican"), "read: \(text)")
    #expect(!text.contains("marmalade"), "read: \(text)")
}

@Test func recentFramesCropTheWindowAtTheChosenDensity() throws {
    let full = RecentFrames { _ in display }
    let halved = RecentFrames(pixelsPerPoint: 1) { _ in display }
    for frames in [full, halved] {
        frames.keep(try displayFrame(inside: ["x"]), processID: 7, windowTitle: "Canvas")
    }

    let big = try #require(full.picture(for: request()))
    let small = try #require(halved.picture(for: request()))

    #expect(big.image.width == 800 && big.image.height == 500)
    #expect(big.pixelsPerPoint == 2)
    #expect(small.image.width == 400 && small.image.height == 250)
    #expect(small.pixelsPerPoint == 1)
    #expect(full.latestPictureTime(for: request()) == moment(10))
}

@Test func recentFramesOnlyMatchTheSameWindowSeenAfterItCameToFront() throws {
    let frames = RecentFrames { _ in display }
    frames.keep(try displayFrame(inside: ["x"], at: 10), processID: 7, windowTitle: "Canvas")

    #expect(frames.picture(for: request()) != nil)
    #expect(frames.picture(for: request(processID: 8)) == nil)
    #expect(frames.picture(for: request(title: "Other")) == nil)
    #expect(frames.picture(for: request(notBefore: 10)) == nil)
    #expect(frames.latestPictureTime(for: request(notBefore: 11)) == nil)

    var offScreen = request()
    offScreen.place.frame = CGRect(x: 2_000, y: 0, width: 400, height: 300)
    #expect(frames.picture(for: offScreen) == nil)
}

@Test func recentFramesForgetFramesWithoutAKnownFrontWindow() throws {
    let frames = RecentFrames { _ in display }
    frames.keep(try displayFrame(inside: ["x"]), processID: 7, windowTitle: "Canvas")
    frames.keep(try displayFrame(inside: ["x"]), processID: nil, windowTitle: "Canvas")
    #expect(frames.keptCount == 0)

    frames.keep(try displayFrame(inside: ["x"]), processID: 7, windowTitle: "Canvas")
    frames.forget(displayID: 1)
    #expect(frames.keptCount == 0)

    frames.keep(try displayFrame(inside: ["x"]), processID: 7, windowTitle: "Canvas")
    frames.forgetAll()
    #expect(frames.picture(for: request()) == nil)
}

@Test func pixelCropScalesPointsToPixelsAndRefusesSlivers() {
    let rect = PixelCrop.rect(
        window: CGRect(x: 100, y: 50, width: 200, height: 100),
        display: CGRect(x: 0, y: 0, width: 800, height: 500),
        pixelWidth: 1_600,
        pixelHeight: 1_000
    )
    #expect(rect == CGRect(x: 200, y: 100, width: 400, height: 200))

    let sliver = PixelCrop.rect(
        window: CGRect(x: 790, y: 0, width: 200, height: 100),
        display: CGRect(x: 0, y: 0, width: 800, height: 500),
        pixelWidth: 800,
        pixelHeight: 500
    )
    #expect(sliver == nil)
}

final class FakeFrontReading: FrontWindowCheck, @unchecked Sendable {
    private let lock = NSLock()
    private var current = FrontWindowReading(processID: 7, windowTitle: "Canvas")

    func set(_ reading: FrontWindowReading) {
        lock.withLock { current = reading }
    }

    func blockingReason() -> ExclusionReason? {
        reading().blockedBy
    }

    func reading() -> FrontWindowReading {
        lock.withLock { current }
    }
}

private struct OCRRecorderRig {
    let test: VisualTestFolder
    let source = FakeFrameSource()
    let front = FakeFrontReading()
    let frames = RecentFrames { _ in display }
    let recorder: FrameRecorder

    init() throws {
        test = try VisualTestFolder()
        recorder = FrameRecorder(
            context: test.context,
            source: source,
            frontWindow: front,
            now: { moment(100) },
            recentFrames: frames
        )
    }

    func send(at seconds: TimeInterval) async throws {
        let before = await recorder.frameCounts().seen
        await source.send(squareFrame(x: Int(seconds) % 200, at: seconds))
        try await waitUntil { await recorder.frameCounts().seen > before }
    }
}

@Test func onlyFramesTheVisualRecordAllowsReachOCR() async throws {
    let rig = try OCRRecorderRig()
    try await rig.recorder.start()

    try await rig.send(at: 1)
    #expect(rig.frames.keptCount == 1)

    rig.front.set(FrontWindowReading(blockedBy: .privateWindow, processID: 7, windowTitle: "x"))
    try await rig.send(at: 2)
    #expect(await rig.recorder.frameCounts().droppedForPrivacy == 1)
    #expect(rig.frames.keptCount == 0)

    rig.front.set(FrontWindowReading(processID: nil, windowTitle: nil))
    try await rig.send(at: 3)
    #expect(rig.frames.keptCount == 0)
    await rig.recorder.stop()
}

@Test func pauseAwayTextOnlyAndDeleteDropTheSharedFrame() async throws {
    var away = RecordingState()
    away.isAway = true
    let stops: [(String, (FrameRecorder) async -> Void)] = [
        ("pause", { await $0.apply(RecordingState(paused: true)) }),
        ("away", { await $0.apply(away) }),
        ("text only", { await $0.apply(RecordingState(visualRecordEnabled: false)) }),
        ("delete", { await $0.discardBuffered() }),
        ("quit", { await $0.stop() }),
    ]
    for (name, stop) in stops {
        let rig = try OCRRecorderRig()
        try await rig.recorder.start()
        try await rig.send(at: 1)
        #expect(rig.frames.keptCount == 1, "before \(name)")

        await stop(rig.recorder)
        #expect(rig.frames.keptCount == 0, "after \(name)")
        await rig.recorder.stop()
    }
}
