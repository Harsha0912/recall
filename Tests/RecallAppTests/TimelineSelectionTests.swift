import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

private let origin = Date(timeIntervalSince1970: 1_700_000_000)

private func speech(
    _ id: Int64?,
    _ from: TimeInterval,
    _ to: TimeInterval,
    stream: AudioStream = .mic
) -> SearchItem {
    SearchItem(
        source: .audio(
            TranscriptRecord(
                id: id,
                stream: stream,
                startedAt: origin.addingTimeInterval(from),
                endedAt: origin.addingTimeInterval(to),
                text: "Speech \(id ?? 0)"
            )
        ),
        snippet: "",
        score: 1,
        foundBy: [.keyword]
    )
}

private func screen(_ at: TimeInterval, updated: TimeInterval? = nil) -> SearchItem {
    SearchItem(
        source: .screen(
            Moment(
                timestamp: origin.addingTimeInterval(at),
                appName: "Notes",
                bundleID: "test.notes",
                windowTitle: "Plan",
                text: "Screen at \(at)",
                source: .accessibility,
                updatedAt: updated.map { origin.addingTimeInterval($0) }
            )
        ),
        snippet: "",
        score: 1,
        foundBy: [.keyword]
    )
}

private func selection(_ items: [SearchItem]) -> TimelineSelection {
    TimelineSelection(periods: TimelineSelection.periods(from: items).kept)
}

private func seconds(_ date: Date) -> TimeInterval { date.timeIntervalSince(origin) }

@Test func timelinePeriodsAreHalfOpenAndNeverWidened() throws {
    let spoken = try #require(TimelinePeriod(speech(4, 10, 15.25)))
    #expect(spoken.source == .speech(.mic, 4))
    #expect(seconds(spoken.start) == 10 && seconds(spoken.end) == 15.25)
    #expect(spoken.contains(origin.addingTimeInterval(10)))
    #expect(spoken.contains(origin.addingTimeInterval(15.125)))
    #expect(!spoken.contains(origin.addingTimeInterval(15.25)))
    #expect(!spoken.contains(origin.addingTimeInterval(9.875)))

    let instant = try #require(TimelinePeriod(screen(30)))
    #expect(instant.isInstant)
    #expect(seconds(instant.start) == 30 && seconds(instant.end) == 30)
    #expect(instant.contains(origin.addingTimeInterval(30)))
    #expect(!instant.contains(origin.addingTimeInterval(30.125)))

    let grown = try #require(TimelinePeriod(screen(40, updated: 52.5)))
    #expect(seconds(grown.start) == 40 && seconds(grown.end) == 52.5)
    let backwards = try #require(TimelinePeriod(screen(40, updated: 12)))
    #expect(backwards.isInstant)
}

@Test func timelineRejectsSpeechWithoutIdentityOrTime() {
    #expect(TimelinePeriod(speech(nil, 0, 5)) == nil)
    #expect(TimelinePeriod(speech(1, 5, 5)) == nil)
    #expect(TimelinePeriod(speech(1, 5, 2)) == nil)
    let resolved = TimelineSelection.periods(from: [speech(nil, 0, 5), speech(2, 0, 5)])
    #expect(resolved.kept.map(\.source) == [.speech(.mic, 2)])
    #expect(resolved.rejected == 1)
}

@Test func timelineOrdersAReversedSelectionAndDropsRepeats() {
    let shot = screen(30)
    let items = [speech(9, 60, 64, stream: .system), shot, speech(3, 0, 5), shot, speech(3, 0, 5)]
    let ordered = selection(items)
    #expect(ordered.periods.map(\.source).count == 3)
    #expect(ordered.periods.map { seconds($0.start) } == [0, 30, 60])
    #expect(ordered.stretches.count == 3)
    #expect(selection(items.reversed()).stretches.map(\.start) == ordered.stretches.map(\.start))
}

@Test func timelineJoinsTouchingPeriodsAndKeepsGapsApart() {
    let joined = selection([
        speech(1, 0, 5), speech(2, 5, 8, stream: .system), screen(6), speech(3, 20, 25),
    ])
    #expect(joined.stretches.count == 2)
    #expect(joined.stretches[0].periods.count == 3)
    #expect(seconds(joined.stretches[0].end) == 8)
    #expect(joined.skipped(before: 1) == 12)
    #expect(joined.skipped(before: 0) == nil)
    #expect(joined.starts == [0, 8])
    #expect(joined.length == 13)
}

@Test func timelineInstantAtTheEndOfAStretchStaysReachable() throws {
    let shot = screen(8)
    let source = try #require(TimelinePeriod(shot)).source
    let picked = selection([speech(3, 20, 25), shot, speech(1, 0, 8)])
    #expect(picked.starts == [0, 8, 10])
    #expect(picked.skipped(before: 1) == 0)
    let offset = try #require(picked.offset(of: source))
    let place = try #require(picked.place(at: offset))
    #expect(place.stretch == 1 && seconds(place.time) == 8)
    #expect(picked.stretches[1].periods.map(\.source) == [source])

    let together = selection([screen(8), screen(8), speech(4, 8, 9)])
    #expect(together.stretches.count == 1)
    #expect(together.stretches[0].periods.count == 3)
    for order in [
        [speech(1, 0, 8), shot, speech(4, 8, 9)], [speech(4, 8, 9), shot, speech(1, 0, 8)],
    ] {
        let joined = selection(order)
        #expect(joined.starts == [0])
        #expect(joined.offset(of: source) == 8)
        #expect(joined.place(at: 8).map { seconds($0.time) } == 8)
    }
    let grown = screen(8, updated: 12)
    #expect(selection([speech(1, 0, 8), shot, grown]).starts == [0])
    #expect(selection([grown, shot, speech(1, 0, 8)]).starts == [0])
}

@Test func timelineLayoutStaysUsableWithManySeparateMoments() throws {
    let picked = selection((0..<60).map { speech(Int64($0), Double($0) * 10, Double($0) * 10 + 2) })
    #expect(picked.stretches.count == 60)
    let layout = TimelineLayout(selection: picked, width: 480)
    #expect(layout.scale > 0)
    #expect(layout.gap > 0 && layout.gap < TimelineLayout.gapWidth)
    #expect(abs(layout.x(offset: picked.length) - 480) < 0.001)
    for index in [0, 17, 59] {
        let offset = picked.starts[index] + 1
        #expect(abs(layout.offset(x: layout.x(offset: offset)) - offset) < 0.0001)
        let place = try #require(picked.place(at: layout.offset(x: layout.origin(of: index) + 1)))
        #expect(place.stretch == index)
    }
    #expect(TimelineLayout(selection: picked, width: 0).offset(x: 10) == 0)
}

@Test func timelinePlayheadNeverLandsInAnUnselectedGap() throws {
    let picked = selection([speech(3, 20, 25), speech(1, 0, 5), speech(2, 5, 8)])
    var offset: TimeInterval = 0
    while offset <= picked.length {
        let place = try #require(picked.place(at: offset))
        let time = seconds(place.time)
        #expect((0...8).contains(time) || (20...25).contains(time))
        offset += 0.125
    }
    #expect(picked.place(at: 7.875).map { seconds($0.time) } == 7.875)
    let next = try #require(picked.place(at: 8))
    #expect(next.stretch == 1 && seconds(next.time) == 20)
    #expect(picked.place(at: -3).map { seconds($0.time) } == 0)
    #expect(picked.place(at: 99).map { seconds($0.time) } == 25)
    #expect(picked.offset(of: .speech(.mic, 3)) == 8)
    #expect(picked.offset(of: .speech(.mic, 2)) == 5)
    #expect(picked.offset(of: .speech(.mic, 77)) == nil)
    #expect(selection([]).place(at: 0) == nil)
}

@Test func timelineInstantHoldsTheRecordedClockStill() throws {
    let single = selection([screen(30)])
    #expect(single.length == TimelineStretch.instantDwell)
    for offset in [0, 0.5, 1.75, 2] {
        #expect(single.place(at: offset).map { seconds($0.time) } == 30)
    }
    let mixed = selection([screen(30), speech(1, 40, 41)])
    #expect(mixed.starts == [0, 2])
    #expect(mixed.place(at: 2.5).map { seconds($0.time) } == 40.5)
}

@Test func timelineLayoutMapsThePointerOnlyOntoSelectedTime() throws {
    let picked = selection([speech(1, 0, 6), speech(2, 100, 104)])
    let layout = TimelineLayout(selection: picked, width: 526)
    #expect(layout.scale == 50)
    #expect(layout.origin(of: 0) == 0)
    #expect(layout.gap == TimelineLayout.gapWidth)
    #expect(layout.origin(of: 1) == 300 + TimelineLayout.gapWidth)
    for offset in stride(from: 0.0, through: 10, by: 0.5) {
        #expect(abs(layout.offset(x: layout.x(offset: offset)) - offset) < 0.0001)
    }
    let insideGap = layout.offset(x: 300 + TimelineLayout.gapWidth / 2)
    let landed = try #require(picked.place(at: insideGap))
    #expect(landed.stretch == 1 && seconds(landed.time) == 100)
    #expect(layout.offset(x: -40) == 0)
    #expect(layout.offset(x: 9_000) == picked.length)
    let block = layout.span(
        from: origin.addingTimeInterval(101),
        to: origin.addingTimeInterval(500),
        in: 1
    )
    #expect(block.lowerBound == layout.origin(of: 1) + 50)
    #expect(block.upperBound == layout.origin(of: 1) + 200)
    #expect(TimelineLayout(selection: selection([]), width: 500).offset(x: 20) == 0)
}

@Test func timelineClockTextIsCompact() {
    #expect(TimelineClock.elapsed(0) == "0:00")
    #expect(TimelineClock.elapsed(65.9) == "1:05")
    #expect(TimelineClock.elapsed(-4) == "0:00")
    #expect(TimelineClock.skipped(42) == "42s")
    #expect(TimelineClock.skipped(719) == "11m")
    #expect(TimelineClock.skipped(7_300) == "2h")
    #expect(TimelineClock.skipped(200_000) == "2d")
}

@Test func aTimelineRangeNamesTheLastDayWhenItDiffers() throws {
    let calendar = Calendar.current
    func date(_ day: Int, _ hour: Int) throws -> Date {
        try #require(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))
        )
    }
    func name(_ date: Date) -> String { date.formatted(.dateTime.month(.abbreviated).day()) }
    func clock(_ date: Date) -> String { date.formatted(date: .omitted, time: .standard) }
    let start = try date(1, 9)
    let sameDay = try date(1, 15)
    let later = try date(5, 8)
    let from = "\(name(start)), \(clock(start))"

    #expect(TimelineClock.range(from: start, to: start) == from)
    #expect(TimelineClock.range(from: start, to: sameDay) == "\(from) to \(clock(sameDay))")
    #expect(
        TimelineClock.range(from: start, to: later) == "\(from) to \(name(later)), \(clock(later))"
    )
}
