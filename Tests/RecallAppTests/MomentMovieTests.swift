import AppKit
import CoreVideo
import RecallCore
import RecallKit
import RecallStorage
import Testing
import os

@testable import RecallApp
@testable import RecallScreen

private func twoColorMovie(first: UInt32 = 0xFFFF0000, second: UInt32 = 0xFF0000FF) async throws
    -> Data
{
    let encoder = try SegmentEncoder(width: 320, height: 192)
    let start = try solidFrame(bgra: first)
    let end = try solidFrame(bgra: second)
    let wroteFirst = try await encoder.append(start, at: 0)
    let wroteSecond = try await encoder.append(end, at: 0.75)
    try #require(wroteFirst && wroteSecond)
    return try await encoder.finish(at: 1.5)
}

@Test(.timeLimit(.minutes(1)))
func momentMovieShowsTheFrameAtTheRequestedMillisecond() async throws {
    let movie = MomentDetailMemoryMovie(data: try await twoColorMovie())

    let later = try await movie.image(at: 750, elapsed: 0.75)
    await #expect(throws: FrameReaderError.unverifiedFrame) {
        _ = try await movie.image(at: 734, elapsed: 0.734)
    }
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

private extension SegmentSaver {
    @discardableResult
    func saveMovie(_ movie: Data, at time: Date, display: UInt32 = 1) throws -> VideoSegment {
        let start = time.addingTimeInterval(-0.75)
        return try save(
            ClosedSegment(
                displayID: display,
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
    try saver.saveMovie(movie, at: fixture.start.addingTimeInterval(-10))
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
            try saver.saveMovie(movie, at: fixture.start)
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

@MainActor @Test(.timeLimit(.minutes(1)))
func panelSeeksAcrossDisplaysWithMatchingMovieOffsets() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.screen(-10, app: "Notes", text: "Open the atlas")
    try fixture.screen(0, app: "Slides", text: "Next slide")
    let context = fixture.context
    let results = try await fixture.search.results(.init(query: ""))
    let notes = try #require(
        results.items.first { $0.time == fixture.start.addingTimeInterval(-10) }
    )
    let slides = try #require(results.items.first { $0.time == fixture.start })
    let saver = SegmentSaver(database: context.database, mediaFiles: context.mediaFiles)
    let redBlue = try await twoColorMovie()
    let yellowCyan = try await twoColorMovie(first: 0xFFFFFF00, second: 0xFF00FFFF)
    let a = try saver.saveMovie(redBlue, at: notes.time, display: 1)
    let b = try saver.saveMovie(yellowCyan, at: slides.time, display: 2)
    let model = MomentDetailModel()
    defer { model.stop() }

    for (item, segment) in [(slides, b), (notes, a), (slides, b)] {
        await model.load(item: item, context: context)
        #expect(model.frameIndex == 1)
        for index in [1, 0, 1] {
            if model.frameIndex != index {
                model.scrub(to: index)
                await model.loadFrame(context: context)
            }
            let frame = try #require(model.frame)
            #expect(frame.displayID == segment.displayID)
            #expect(frame.videoSegmentID == segment.id)
            #expect(frame.offsetMilliseconds == index * 750)
            let image = try #require(
                model.image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            )
            let color = try centerColor(image)
            #expect(index == 0 ? color.redComponent > 0.8 : color.redComponent < 0.2)
            #expect(index == 1 ? color.blueComponent > 0.8 : color.blueComponent < 0.2)
            #expect(
                segment.displayID == 2 ? color.greenComponent > 0.8 : color.greenComponent < 0.2
            )
        }
    }
    guard case .screen(let other) = notes.source else {
        Issue.record("Expected a screen moment")
        return
    }
    let frame = try #require(model.frame)
    let error = await #expect(throws: CocoaError.self) {
        _ = try await MomentMovieReader().image(frame: frame, momentID: other.id, context: context)
    }
    #expect(error?.code == .fileNoSuchFile)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func anOpenPageDropsItsPictureWhenOnlyThePictureIsDeleted() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.screen(0)
    let context = fixture.context
    let item = try #require(try await fixture.search.results(.init(query: "")).items.first)
    let saver = SegmentSaver(database: context.database, mediaFiles: context.mediaFiles)
    try saver.saveMovie(try await twoColorMovie(), at: fixture.start)
    let model = MomentDetailModel()
    await model.load(item: item, context: context, now: fixture.start.addingTimeInterval(3_600))
    await model.recheck(item: item, context: context)
    try #require(model.image != nil)

    _ = try context.database.video.deleteFrames(from: .distantPast, to: .distantFuture)
    await model.recheck(item: item, context: context)

    #expect(model.canShowDetails)
    #expect(model.image == nil)
    #expect(model.previewMessage == "This frame is no longer available.")
}

@MainActor @Test(.timeLimit(.minutes(1)))
func aPictureThatCouldNotBeFetchedIsNotCalledGone() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.screen(0)
    let context = fixture.context
    let item = try #require(try await fixture.search.results(.init(query: "")).items.first)
    let saver = SegmentSaver(database: context.database, mediaFiles: context.mediaFiles)
    try saver.saveMovie(try await twoColorMovie(), at: fixture.start)
    let later = fixture.start.addingTimeInterval(3_600)
    let model = MomentDetailModel()
    await model.load(item: item, context: context, now: later)
    let frame = try #require(model.frame)
    let segment = try #require(try context.database.video.segment(id: frame.videoSegmentID))
    try context.mediaFiles.store().delete(segment.file)

    let asked = OSAllocatedUnfairLock(initialState: [String]())
    let offline = OffloadedMedia(
        mediaFolder: MediaFolder(dataDirectory: context.dataDirectory)
    ) { file in
        asked.withLock { $0.append(file) }
        throw URLError(.notConnectedToInternet)
    }
    let again = MomentDetailModel()
    await again.load(item: item, context: context, offloaded: offline, now: later)

    #expect(asked.withLock { $0 } == [segment.file])
    #expect(again.canShowDetails)
    #expect(again.image == nil)
    #expect(again.previewMessage == "Recall couldn’t load this frame.")
}
