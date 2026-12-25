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
        func add(_ item: SearchItem) -> SearchPictures.Picture? {
            times.append(item.time)
            guard !fails, let image = PictureBench.dot() else { return nil }
            return SearchPictures.Picture(
                image: image,
                frame: FrameRecord(
                    capturedAt: item.time,
                    displayID: 1,
                    videoSegmentID: 1,
                    offsetMilliseconds: 0
                )
            )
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
        let picture = try #require(await reader.picture(for: shot)).image
        let image = NSImage(cgImage: picture, size: .zero)
        #expect(try TimelineFixture.color(of: image).redComponent > 0.8)
        #expect(picture.width <= 200)
        #expect(await reader.picture(for: try fixture.moment(400)) == nil)
    }

    @Test(
        arguments: [
            (nil, nil, false, 22),
            (nil, 40, false, 22),
            (nil, 26, false, 19.75),
            (nil, 26, true, 22),
            (24, 26, false, 22),
        ] as [(TimeInterval?, TimeInterval?, Bool, TimeInterval)]
    )
    func afterAQuickPageChangeARowAndItsMomentShowTheirOwnPage(
        updated: TimeInterval?,
        next: TimeInterval?,
        nextIsRecall: Bool,
        shown: TimeInterval
    ) async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        _ = try fixture.moment(10, updated: 18, app: "Before")
        let page = try fixture.moment(20, updated: updated, app: "After")
        if let next {
            let bundleID = nextIsRecall ? OwnApp.bundleID : nil
            _ = try fixture.moment(next, app: "Next", bundleID: bundleID)
        }
        try await fixture.movie(19, first: 0xFFFF_0000, second: 0xFFFF_0000)
        let own = try await fixture.movie(22, first: 0xFF00_00FF, second: 0xFF00_00FF)
        let reader = SearchPictureReader(context: fixture.context)

        let picture = try #require(await reader.picture(for: page))
        let color = try TimelineFixture.color(of: NSImage(cgImage: picture.image, size: .zero))
        #expect((color.blueComponent > 0.8) == (shown == 22))
        #expect((color.redComponent > 0.8) == (shown != 22))
        #expect(picture.frame.capturedAt == fixture.start.addingTimeInterval(shown))

        let model = MomentDetailModel()
        defer { model.stop() }
        await model.load(item: page, context: fixture.context)
        #expect(model.frame == picture.frame)
        #expect(model.snapshot?.frames.count == 4)
        #expect(model.frameIndex == model.snapshot?.opening)

        try fixture.context.database.video.deleteSegment(id: try #require(own.id))
        let left = try #require(await reader.picture(for: page))
        #expect(left.frame.capturedAt == fixture.start.addingTimeInterval(19.75))
    }

    @Test(arguments: ["hidden", "emptied"])
    func aHiddenOrEmptiedNextPageStillCountsAsTheNextPage(_ kind: String) async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let context = fixture.context
        if kind == "hidden" {
            try JSONSerialization.data(withJSONObject: ["claudeHiddenBundleIDs": ["test.Vault"]])
                .write(to: context.dataDirectory.appendingPathComponent("config.json"))
        }
        let page = try fixture.moment(20, app: "After")
        let neighbor = try fixture.moment(26, app: "Vault")
        if kind == "emptied" {
            guard case .screen(var emptied) = neighbor.source else { return }
            emptied.windowTitle = ""
            emptied.text = ""
            try context.database.moments.update(emptied)
        }
        try await fixture.movie(19, first: 0xFFFF_0000, second: 0xFFFF_0000)
        try await fixture.movie(22, first: 0xFF00_00FF, second: 0xFF00_00FF)

        let picture = await SearchPictureReader(context: context).picture(for: page)
        let model = MomentDetailModel()
        defer { model.stop() }
        await model.load(item: page, context: context)

        let expected = fixture.start.addingTimeInterval(19.75)
        #expect(picture?.frame.capturedAt == expected)
        #expect(model.frame?.capturedAt == expected)
    }

    @Test func aMomentThatIsStillGrowingKeepsItsPicture() async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let shot = try fixture.moment(20, updated: 23)
        try await fixture.movie(20.5, first: 0xFFFF_0000, second: 0xFF00_00FF)
        guard case .screen(var older) = shot.source else { return }
        older.updatedAt = fixture.start.addingTimeInterval(21)
        var row = shot
        row.source = .screen(older)
        let reader = SearchPictureReader(context: fixture.context)
        #expect(await reader.picture(for: row) != nil)
        #expect(SearchPictures.Key(row) == SearchPictures.Key(shot))
    }

    @Test func speechShowsOnlyAFrameFromWhenItBeganWhileItIsSaved() async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        _ = try fixture.moment(18, updated: 30)
        try await fixture.movie(20.5, first: 0xFFFF_0000, second: 0xFF00_00FF)
        let line = try fixture.speech(21, length: 3)
        let early = try fixture.speech(18, length: 4)
        let reader = SearchPictureReader(context: fixture.context)
        #expect(await reader.picture(for: line) != nil)
        #expect(await reader.picture(for: early) == nil)
        try fixture.context.database.transcripts.delete(
            from: fixture.start.addingTimeInterval(20.9),
            to: fixture.start.addingTimeInterval(25)
        )
        #expect(await reader.picture(for: line) == nil)
    }

    @Test func picturesFollowTheCheckOfTheWindowInUse() async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let shot = try fixture.moment(20, updated: 23)
        try await fixture.movie(20.5, first: 0xFFFF_0000, second: 0xFF00_00FF)
        let model = SearchPanelModel()
        var first = true
        model.access = { first }
        let pictures = model.showPictures(from: fixture.context)
        pictures.want([shot])
        await pictures.settled()
        #expect(pictures.image(for: shot) != nil)
        first = false
        #expect(pictures.image(for: shot) == nil)
        model.access = { true }
        #expect(model.showPictures(from: fixture.context) === pictures)
        #expect(pictures.image(for: shot) != nil)
    }

    @Test(arguments: [(0, false), (2, false), (24, true)])
    func onlyAFullyBlackPictureIsLeftOut(line: Int, isShown: Bool) throws {
        let canvas = try #require(
            CGContext(
                data: nil,
                width: 1_280,
                height: 800,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        canvas.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        canvas.fill(CGRect(x: 0, y: 0, width: 1_280, height: 800))
        let shade = CGFloat(line) / 255
        canvas.setFillColor(red: shade, green: shade, blue: shade, alpha: 1)
        canvas.fill(CGRect(x: 200, y: 400, width: 300, height: 20))
        let small = SearchPictureReader.small(try #require(canvas.makeImage()))
        #expect((small != nil) == isShown)
    }

    @Test func aDeletedMomentHasNoPicture() async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let reader = SearchPictureReader(context: fixture.context)
        #expect(await reader.picture(for: moment(0)) == nil)
    }

    @Test(arguments: [true, false])
    func speechNeverBorrowsAPictureOfRecallsOwnWindow(own: Bool) async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let shown = try fixture.moment(18, updated: 30, bundleID: own ? OwnApp.bundleID : nil)
        guard case .screen(let moment) = shown.source else { return }
        try await fixture.movie(
            20.5,
            first: 0xFFFF_0000,
            second: 0xFF00_00FF,
            copies: own ? [moment.id] : []
        )
        let line = try fixture.speech(21, length: 3)
        let screen = try await TimelineEvidence.screen(
            during: RecentReplayWindow(start: line.time, end: line.time.addingTimeInterval(3)),
            context: fixture.context
        )
        #expect(screen.frame(at: line.time)?.momentID == moment.id)
        let reader = SearchPictureReader(context: fixture.context)
        #expect(await (reader.picture(for: line) == nil) == own)
    }

    @Test(arguments: ["video", "moment"])
    func aPictureGoesWhenItsRecordingIsDeleted(_ kind: String) async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let shot = try fixture.moment(20, updated: 23)
        try await fixture.movie(20.5, first: 0xFFFF_0000, second: 0xFF00_00FF)
        let pictures = SearchPictures(context: fixture.context) { true }
        pictures.want([shot])
        await pictures.settled()
        pictures.show([shot])
        await pictures.dropDeleted()
        #expect(pictures.image(for: shot) != nil && pictures.frames.count == 1)
        var events: [String] = []
        pictures.changing = { events.append("changing") }
        pictures.changed = { events.append("changed") }
        let frame = try #require(pictures.frames.first)
        if kind == "video" {
            try fixture.context.database.video.deleteSegment(id: frame.videoSegmentID)
        } else {
            _ = try fixture.context.database.deleteRecords(
                from: fixture.start.addingTimeInterval(19),
                to: fixture.start.addingTimeInterval(24)
            )
        }
        await pictures.dropDeleted()
        #expect(pictures.image(for: shot) == nil)
        #expect(events == ["changing", "changed"])
        pictures.show([shot])
        #expect(pictures.frames.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func deletedPicturesAreNoticedWithoutAnyChangeToTheList() async {
        let bench = PictureBench()
        let saved = Saved()
        let pictures = SearchPictures(
            load: { [asked = bench.asked] in await asked.add($0) },
            check: { await saved.check($0) },
            recheck: .milliseconds(5),
            allowed: { true }
        )
        let rows = [moment(0), moment(10)]
        pictures.want(rows)
        await pictures.settled()
        await saved.lose(rows[0].time)
        while pictures.image(for: rows[0]) != nil, !Task.isCancelled { await Task.yield() }
        #expect(pictures.image(for: rows[0]) == nil)
        #expect(pictures.image(for: rows[1]) != nil)
        pictures.clear()
        #expect(pictures.image(for: rows[1]) == nil)
    }
}

private actor Saved {
    private var lost: Set<Date> = []

    func lose(_ time: Date) { lost.insert(time) }

    func check(_ shown: [SearchPictures.Shown]) -> [Bool] {
        shown.map { !lost.contains($0.item.time) }
    }
}
