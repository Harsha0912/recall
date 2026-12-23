import AppKit
import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

@MainActor @Test(.timeLimit(.minutes(1)))
func anOpenSpokenDetailClearsThePictureWhenItsScreenGoes() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    _ = try fixture.moment(0, app: "Notes")
    try await fixture.movie(10, first: 0xFFFF_0000, second: 0xFF00_00FF)
    let tape = try fixture.recording(8, seconds: 6)
    let spoken = try fixture.speech(9, length: 4, segment: tape)
    let model = MomentDetailModel()
    await model.load(item: spoken, context: context, now: fixture.start.addingTimeInterval(3_600))
    model.seek(to: 1.2)
    await model.settled()
    await model.recheck(item: spoken, context: context)
    try #require(model.image != nil)

    try context.database.moments.delete(from: .distantPast, to: .distantFuture)
    await model.recheck(item: spoken, context: context)

    #expect(model.canShowDetails)
    #expect(model.image == nil)
    #expect(model.previewMessage == "This frame is no longer available.")
}

@MainActor @Test(.timeLimit(.minutes(1)))
func anOpenSpokenDetailClearsALocalOnlyScreenThatGoes() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    let tape = try fixture.recording(8, seconds: 6)
    let spoken = try fixture.speech(9, length: 4, segment: tape)
    try await LocalPlayRig.save(into: context, at: fixture.start.addingTimeInterval(8.75))
    let model = MomentDetailModel()
    await model.load(item: spoken, context: context, now: fixture.start.addingTimeInterval(3_600))
    model.seek(to: 0)
    await model.settled()
    try #require(model.localPicture != nil && model.image != nil)
    await model.recheck(item: spoken, context: context)
    #expect(model.localPicture != nil && model.image != nil)

    _ = try RecentDeleter(
        database: context.database,
        mediaFolder: MediaFolder(dataDirectory: context.dataDirectory)
    ).delete(
        from: fixture.start.addingTimeInterval(8.5),
        to: fixture.start.addingTimeInterval(8.95)
    )
    await model.recheck(item: spoken, context: context)
    await model.settled()

    #expect(model.canShowDetails)
    #expect(model.localPicture == nil)
    #expect(model.image == nil)
}

@MainActor @Test(.timeLimit(.minutes(1)), arguments: [false, true])
func anOpenPictureOfAnEmptiedPageStaysOnlyWhileItsFrameDoes(keepsFrame: Bool) async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    _ = try fixture.moment(0, app: "Notes")
    try await fixture.movie(10, first: 0xFFFF_0000, second: 0xFF00_00FF)
    let tape = try fixture.recording(8, seconds: 6)
    let spoken = try fixture.speech(9, length: 4, segment: tape)
    let model = MomentDetailModel()
    await model.load(item: spoken, context: context, now: fixture.start.addingTimeInterval(3_600))
    model.seek(to: 1.2)
    await model.settled()
    try #require(model.image != nil)

    let pages = try context.database.moments.moments(from: .distantPast, to: .distantFuture)
    var page = try #require(pages.first)
    page.windowTitle = ""
    page.url = nil
    page.text = ""
    try context.database.moments.update(page)
    if !keepsFrame {
        _ = try context.database.video.deleteFrames(from: .distantPast, to: .distantFuture)
    }
    await model.recheck(item: spoken, context: context)

    #expect(model.canShowDetails)
    #expect((model.image != nil) == keepsFrame)
}
