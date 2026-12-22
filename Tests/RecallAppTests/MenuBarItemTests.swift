import AppKit
import CoreGraphics
import RecallKit
import Testing

@testable import RecallApp

private let screen = CGRect(x: 0, y: 0, width: 1_512, height: 982)
private let inBar = CGRect(x: 1_200, y: 958, width: 30, height: 24)

@Test func anItemDrawnOnAScreenCountsAsShown() {
    #expect(
        MenuBarItemPlace.isShown(
            windowVisible: true,
            occlusionVisible: true,
            frame: inBar,
            screens: [screen]
        )
    )
}

@Test func anItemMacOSDidNotDrawIsNotShown() {
    let cases: [(Bool, Bool, CGRect)] = [
        (false, true, inBar),
        (true, false, inBar),
        (true, true, CGRect(x: -4_000, y: 958, width: 30, height: 24)),
        (true, true, CGRect(x: 1_200, y: 958, width: 0, height: 24)),
    ]
    for (visible, occlusion, frame) in cases {
        #expect(
            !MenuBarItemPlace.isShown(
                windowVisible: visible,
                occlusionVisible: occlusion,
                frame: frame,
                screens: [screen]
            )
        )
    }
}

@Test func aHiddenItemIsReportedOnlyAfterItStaysHiddenForFiveSeconds() {
    var watch = MenuBarItemWatch()

    #expect(watch.saw(shown: true, at: 0) == true)
    #expect(watch.saw(shown: true, at: 1) == nil)
    #expect(watch.saw(shown: false, at: 2) == nil)
    #expect(watch.saw(shown: true, at: 3) == nil)
    #expect(watch.saw(shown: false, at: 4) == nil)
    #expect(watch.saw(shown: false, at: 8) == nil)
    #expect(watch.saw(shown: false, at: 9) == false)
    #expect(watch.saw(shown: false, at: 20) == nil)
    #expect(watch.saw(shown: true, at: 21) == true)
}

@MainActor
@Test func everyStateDrawsAnIconOfTheSameSizeAndCallModeMakesItWider() throws {
    var sizes: Set<CGFloat> = []
    for glyph in StatusIconModel.Glyph.allCases {
        let image = try #require(
            StatusIconImage.make(StatusIconModel(glyph: glyph, showsCallMark: false, tooltip: "x"))
        )
        #expect(image.isTemplate)
        #expect(image.size.height == StatusIconImage.side)
        sizes.insert(image.size.width)
    }
    #expect(sizes == [StatusIconImage.side])
    let call = try #require(
        StatusIconImage.make(
            StatusIconModel(glyph: .recording, showsCallMark: true, tooltip: "x")
        )
    )
    #expect(call.size.width > StatusIconImage.side)
}

@MainActor
@Test func theMenuBarMarkIsAnArchOpenAtTheBottomAndEveryStateLooksDifferent() throws {
    let side = Int(StatusIconImage.side)
    var drawings: [[CGFloat]] = []
    for glyph in StatusIconModel.Glyph.allCases {
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: side,
                pixelsHigh: side,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        RecallMark.draw(glyph, in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        func ink(_ x: Int, _ y: Int) -> CGFloat { bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0 }
        #expect(ink(9, 2) > 0.9)
        #expect(ink(2, 9) > 0.9)
        #expect(ink(15, 9) > 0.9)
        #expect(ink(9, 16) == 0)
        drawings.append((0..<side * side).map { ink($0 % side, $0 / side) })
    }
    for first in drawings.indices {
        for second in drawings.indices where second < first {
            let change = zip(drawings[first], drawings[second]).map { abs($0 - $1) }.reduce(0, +)
            #expect(change > 6)
        }
    }
}
