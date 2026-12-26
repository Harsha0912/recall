import AppKit
import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

private actor SlowFirstPicture {
    private var isAsked = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var held: CheckedContinuation<Void, Never>?

    func load(_ item: SearchItem) async -> SearchPictures.Picture? {
        if !isAsked {
            isAsked = true
            waiter?.resume()
            waiter = nil
            await withCheckedContinuation { held = $0 }
        }
        return Self.picture(at: item.time)
    }

    func untilAsked() async {
        guard !isAsked else { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func release() {
        held?.resume()
        held = nil
    }

    private static func picture(at time: Date) -> SearchPictures.Picture? {
        let canvas = CGContext(
            data: nil,
            width: 4,
            height: 4,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        return canvas?.makeImage().map {
            SearchPictures.Picture(
                image: $0,
                frame: FrameRecord(
                    capturedAt: time,
                    displayID: 1,
                    videoSegmentID: 1,
                    offsetMilliseconds: 0
                )
            )
        }
    }
}

private func picturedPage(_ offset: TimeInterval) -> SearchItem {
    SearchItem(
        source: .screen(
            Moment(
                timestamp: Date(timeIntervalSince1970: 1_700_000_000 + offset),
                appName: "Notes",
                bundleID: "test.notes",
                windowTitle: "Plan",
                text: "Page \(Int(offset))",
                source: .accessibility
            )
        ),
        snippet: "",
        score: 1,
        foundBy: [.keyword]
    )
}

@MainActor
@Test func aPictureThatArrivesAfterItsRowLeftIsDropped() async {
    let slow = SlowFirstPicture()
    let pictures = SearchPictures(load: { await slow.load($0) }, allowed: { true })
    defer { pictures.clear() }
    let left = picturedPage(0)
    let kept = picturedPage(10)
    pictures.want([left, kept])
    await slow.untilAsked()

    pictures.keepOnly([kept])
    await slow.release()
    await pictures.settled()

    #expect(pictures.image(for: kept) != nil)
    #expect(pictures.image(for: left) == nil)
}

@Test func newSpeechNeverLendsItsPictureToAnOldRow() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(18, updated: 30)
    try await fixture.movie(20.5, first: 0xFFFF_0000, second: 0xFF00_00FF)
    let old = try fixture.speech(21, length: 3, text: "Old words")
    let reader = SearchPictureReader(context: fixture.context)
    try #require(await reader.picture(for: old) != nil)
    try fixture.context.database.transcripts.delete(
        from: fixture.start.addingTimeInterval(20.9),
        to: fixture.start.addingTimeInterval(25)
    )
    let new = try fixture.speech(21, length: 3, text: "New words")
    try #require(new.rowKey == old.rowKey)

    #expect(await reader.picture(for: new) != nil)
    #expect(await reader.picture(for: old) == nil)
}
