import CoreGraphics
import Foundation
import Testing

@testable import RecallScreen

private func textScreen(cursor: Bool = false, extraLine: Bool = false) -> LumaThumbnail {
    let buffer = PixelBuffers.make(width: 1_600, height: 900) { context in
        context.setFillColor(gray: 0.1, alpha: 1)
        for row in 0..<20 {
            context.fill(CGRect(x: 40, y: 860 - row * 30, width: 900, height: 14))
        }
        if extraLine {
            context.fill(CGRect(x: 40, y: 200, width: 900, height: 14))
        }
        if cursor {
            context.fill(CGRect(x: 950, y: 290, width: 2, height: 18))
        }
    }
    // swift-format-ignore: NeverForceUnwrap
    return LumaThumbnail(pixelBuffer: buffer!)!
}

@Test func thumbnailIsSmallAndGrey() throws {
    let thumbnail = try #require(LumaThumbnail(pixelBuffer: squareFrame(x: 0, at: 0).pixelBuffer))
    #expect(thumbnail.pixels.count == LumaThumbnail.width * LumaThumbnail.height)
    #expect(thumbnail.pixels[0] > 200)
    #expect(thumbnail.pixels.contains { $0 < 50 })
}

@Test func theSamePictureHasNoChangedBlocks() {
    #expect(textScreen().changedFraction(comparedTo: textScreen(), level: 12) == 0)
}

@Test func aBlinkingCursorIsNotKeptButANewLineIs() {
    var keeper = FrameKeeper(maxFramesPerSecond: 1)
    let first = textScreen()
    #expect(keeper.shouldKeep(first, displayID: 1, at: moment(0)))
    keeper.markKept(first, displayID: 1, at: moment(0))

    #expect(!keeper.shouldKeep(textScreen(cursor: true), displayID: 1, at: moment(2)))
    #expect(keeper.shouldKeep(textScreen(extraLine: true), displayID: 1, at: moment(2)))
}

@Test func framesFasterThanTheCapAreSkipped() {
    var keeper = FrameKeeper(maxFramesPerSecond: 0.5)
    let first = textScreen()
    let changed = textScreen(extraLine: true)
    keeper.markKept(first, displayID: 1, at: moment(0))

    #expect(!keeper.shouldKeep(changed, displayID: 1, at: moment(1)))
    #expect(keeper.shouldKeep(changed, displayID: 1, at: moment(2)))
}

@Test func eachDisplayHasItsOwnLastFrame() {
    var keeper = FrameKeeper(maxFramesPerSecond: 1)
    let picture = textScreen()
    keeper.markKept(picture, displayID: 1, at: moment(0))

    #expect(!keeper.shouldKeep(picture, displayID: 1, at: moment(5)))
    #expect(keeper.shouldKeep(picture, displayID: 2, at: moment(5)))
    keeper.reset()
    #expect(keeper.shouldKeep(picture, displayID: 1, at: moment(5)))
}

@Test func forgettingOneThumbnailKeepsTheRateLimitAndOtherDisplays() {
    var keeper = FrameKeeper(maxFramesPerSecond: 0.5)
    let picture = textScreen()
    keeper.markKept(picture, displayID: 1, at: moment(0))
    keeper.markKept(picture, displayID: 2, at: moment(0))

    keeper.forgetThumbnail(displayID: 1)
    #expect(!keeper.shouldKeep(picture, displayID: 1, at: moment(1)))
    #expect(keeper.shouldKeep(picture, displayID: 1, at: moment(2)))
    #expect(!keeper.shouldKeep(picture, displayID: 2, at: moment(2)))
}

@Test func aRequestedPictureNeverCostsTheNextNormalOne() {
    var keeper = FrameKeeper(maxFramesPerSecond: 0.5)
    let first = textScreen()
    let changed = textScreen(extraLine: true)
    keeper.markKept(first, displayID: 1, at: moment(0))
    #expect(keeper.shouldKeep(changed: 1, displayID: 1, at: moment(1), requested: true))
    #expect(!keeper.shouldKeep(changed: 0, displayID: 1, at: moment(1), requested: true))
    keeper.markKept(changed, displayID: 1, at: moment(1.8), requested: true)
    #expect(keeper.shouldKeep(first, displayID: 1, at: moment(2)))
    #expect(!keeper.shouldKeep(changed, displayID: 1, at: moment(2)))
    keeper.markKept(first, displayID: 1, at: moment(2))
    #expect(!keeper.shouldKeep(changed, displayID: 1, at: moment(3)))
}
