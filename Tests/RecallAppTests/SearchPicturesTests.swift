import AppKit
import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

@MainActor
private final class PictureBench {
    var allowed = true
    var now: TimeInterval = 100
    let asked = Asked()

    actor Asked {
        private(set) var times: [Date] = []
        var fails = false
        func add(_ item: SearchItem) -> CGImage? {
            times.append(item.time)
            return fails ? nil : PictureBench.dot()
        }
        func set(fails: Bool) { self.fails = fails }
    }

    nonisolated static func dot() -> CGImage? {
        CGContext(
            data: nil,
            width: 4,
            height: 4,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )?.makeImage()
    }

    func pictures() -> SearchPictures {
        SearchPictures(
            load: { [asked] in await asked.add($0) },
            allowed: { [weak self] in self?.allowed == true },
            clock: { [weak self] in self?.now ?? 0 }
        )
    }
}

private func moment(_ offset: TimeInterval) -> SearchItem {
    SearchItem(
        source: .screen(
            Moment(
                timestamp: Date(timeIntervalSince1970: 1_700_000_000 + offset),
                appName: "Notes",
                bundleID: "test.notes",
                windowTitle: "Plan",
                text: "Synthetic",
                source: .accessibility
            )
        ),
        snippet: "Synthetic",
        score: 1,
        foundBy: [.keyword]
    )
}

@MainActor
struct SearchPicturesTests {
    @Test func visibleRowsLoadOnceAndAMissingPictureIsTriedAgainLater() async {
        let bench = PictureBench()
        let pictures = bench.pictures()
        var changes = 0
        pictures.changed = { changes += 1 }
        let rows = [moment(0), moment(10)]
        pictures.want(rows)
        pictures.want(rows)
        await pictures.settled()
        #expect(await bench.asked.times.count == 2)
        #expect(changes == 2)
        #expect(rows.allSatisfy { pictures.image(for: $0) != nil })

        await bench.asked.set(fails: true)
        let late = moment(20)
        pictures.want([late])
        await pictures.settled()
        #expect(pictures.image(for: late) == nil && changes == 2)
        pictures.want([late])
        await pictures.settled()
        #expect(await bench.asked.times.count == 3)
        bench.now += SearchPictures.retryAfter
        await bench.asked.set(fails: false)
        pictures.want([late])
        await pictures.settled()
        #expect(pictures.image(for: late) != nil)
    }

    @Test func losingAccessHidesEveryPictureAndStopsLoading() async {
        let bench = PictureBench()
        let pictures = bench.pictures()
        let row = moment(0)
        pictures.want([row])
        await pictures.settled()
        #expect(pictures.image(for: row) != nil)
        bench.allowed = false
        #expect(pictures.image(for: row) == nil)
        pictures.want([moment(10)])
        await pictures.settled()
        #expect(await bench.asked.times.count == 1)
        bench.allowed = true
        pictures.clear()
        #expect(pictures.image(for: row) == nil)
    }

    @Test func aRowThatLeavesTheListTakesItsPictureWithIt() async {
        let bench = PictureBench()
        let pictures = bench.pictures()
        let rows = [moment(0), moment(10)]
        pictures.want(rows)
        await pictures.settled()
        pictures.keepOnly([rows[1]])
        #expect(pictures.image(for: rows[0]) == nil && pictures.image(for: rows[1]) != nil)
        let late = moment(20)
        pictures.want([late])
        pictures.keepOnly([rows[1]])
        await pictures.settled()
        #expect(pictures.image(for: late) == nil)
    }

    @Test func aRowShowsTheSameSavedFrameItsMomentOpensWith() async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let shot = try fixture.moment(20, updated: 23)
        try await fixture.movie(20.5, first: 0xFFFF_0000, second: 0xFF00_00FF)
        let reader = SearchPictureReader(context: fixture.context)
        let picture = try #require(await reader.picture(for: shot))
        let image = NSImage(cgImage: picture, size: .zero)
        #expect(try TimelineFixture.color(of: image).redComponent > 0.8)
        #expect(picture.width <= 200)
        #expect(await reader.picture(for: try fixture.moment(400)) == nil)
    }

    @Test func aDeletedMomentHasNoPicture() async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let reader = SearchPictureReader(context: fixture.context)
        #expect(await reader.picture(for: moment(0)) == nil)
    }
}
