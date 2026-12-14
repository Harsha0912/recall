import AppKit
import CoreVideo
import RecallStorage
import Testing

@testable import RecallApp
@testable import RecallScreen

private func twoColorMovie() async throws -> Data {
    let encoder = try SegmentEncoder(width: 320, height: 192)
    let red = try solidFrame(bgra: 0xFFFF0000)
    let blue = try solidFrame(bgra: 0xFF0000FF)
    let wroteRed = try await encoder.append(red, at: 0)
    let wroteBlue = try await encoder.append(blue, at: 0.75)
    try #require(wroteRed && wroteBlue)
    return try await encoder.finish(at: 1.5)
}

@Test(.timeLimit(.minutes(1)))
func momentMovieShowsTheFrameAtTheRequestedMillisecond() async throws {
    let movie = MomentDetailMemoryMovie(data: try await twoColorMovie())

    let later = try await movie.image(at: 750, elapsed: 0.75)
    let earlier = try await movie.image(at: 0, elapsed: 0)
    let second = try centerColor(later)
    let first = try centerColor(earlier)
    #expect(second.blueComponent > 0.8 && second.redComponent < 0.2)
    #expect(first.redComponent > 0.8 && first.blueComponent < 0.2)
}

private func solidFrame(bgra: UInt32) throws -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, 320, 192, kCVPixelFormatType_32BGRA, nil, &buffer)
    let frame = try #require(buffer)
    try #require(CVPixelBufferLockBaseAddress(frame, []) == kCVReturnSuccess)
    defer { CVPixelBufferUnlockBaseAddress(frame, []) }
    let base = try #require(CVPixelBufferGetBaseAddress(frame))
    let count = CVPixelBufferGetBytesPerRow(frame) * CVPixelBufferGetHeight(frame) / 4
    base.initializeMemory(as: UInt32.self, repeating: bgra.littleEndian, count: count)
    return frame
}

private func centerColor(_ image: CGImage) throws -> NSColor {
    let bitmap = NSBitmapImageRep(cgImage: image)
    let color = bitmap.colorAt(x: image.width / 2, y: image.height / 2)
    return try #require(color?.usingColorSpace(.sRGB))
}

@MainActor @Test(.timeLimit(.minutes(1)))
func panelShowsTextThenTheNewlySavedFrameForTheSelectedMoment() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.screen(-10, app: "Other")
    try fixture.screen(0)
    let context = fixture.context
    let results = try await fixture.search.results(.init(query: ""))
    let item = try #require(results.items.first)
    let saver = SegmentSaver(database: context.database, mediaFiles: context.mediaFiles)
    let movie = try await twoColorMovie()
    func save(at time: Date) throws {
        let start = time.addingTimeInterval(-0.75)
        try saver.save(
            ClosedSegment(
                displayID: 1,
                startedAt: start,
                endedAt: time.addingTimeInterval(0.75),
                width: 320,
                height: 192,
                movie: movie,
                frames: [
                    KeptFrame(capturedAt: start, offsetMilliseconds: 0),
                    KeptFrame(capturedAt: time, offsetMilliseconds: 750),
                ]
            )
        )
    }
    try save(at: fixture.start.addingTimeInterval(-10))
    let model = MomentDetailModel()
    var checks = 0
    await model.load(
        item: item,
        context: context,
        now: fixture.start,
        wait: { _ in
            checks += 1
            try #require(checks == 1)
            #expect(!model.loading)
            #expect(model.snapshot != nil)
            #expect(model.waitingForFrames)
            #expect(model.image == nil)
            #expect(model.previewMessage == nil)
            #expect(model.frameAccessibilityLabel == nil)
            try save(at: fixture.start)
        }
    )
    #expect(checks == 1)
    #expect(!model.waitingForFrames)
    #expect(model.snapshot?.frames.count == 2)
    #expect(model.frame?.capturedAt == fixture.start)
    let image = try #require(
        model.image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    )
    let color = try centerColor(image)
    #expect(color.blueComponent > 0.8 && color.redComponent < 0.2)

    #expect(MomentDetailModel.frameCaption == "Nearby frame")
    func checkFrameLabel(at date: Date) {
        let time = date.formatted(date: .abbreviated, time: .standard)
        #expect(
            model.frameAccessibilityLabel == "Nearby frame, \(time). The captured text may differ."
        )
    }
    checkFrameLabel(at: fixture.start)
    model.scrub(to: 0)
    #expect(model.image == nil)
    #expect(model.frameAccessibilityLabel == nil)
    await model.loadFrame(context: context)
    checkFrameLabel(at: fixture.start.addingTimeInterval(-0.75))
    model.scrub(to: 1)
    await model.loadFrame(context: context)
    checkFrameLabel(at: fixture.start)

    let displayed = try #require(model.scrubRevision)
    model.scrub(to: 1)
    model.scrub(to: 2)
    #expect(model.scrubRevision == displayed)
    #expect(model.image != nil)
    model.scrub(to: 0)
    model.scrub(to: 1)
    #expect(model.image == nil)
    #expect(model.frameLoading)
    #expect(model.frameAccessibilityLabel == nil)
    let returned = try #require(model.scrubRevision)
    #expect(returned != displayed)
    if returned != displayed {
        await model.loadFrame(context: context)
    }
    #expect(!model.frameLoading)
    #expect(model.scrubRevision == returned)
    checkFrameLabel(at: fixture.start)

    try context.database.moments.deleteMoments(since: fixture.start)
    model.scrub(to: 0)
    await model.loadFrame(context: context)
    #expect(model.image == nil)
    #expect(model.frameAccessibilityLabel == nil)
    model.stop()
    #expect(model.scrubRevision == nil)
}
