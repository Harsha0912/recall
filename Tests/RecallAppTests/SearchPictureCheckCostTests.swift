import AppKit
import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

private func processSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
    let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
    return user + system
}

@MainActor
@Test func whatCheckingTheShownPicturesCosts() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let database = fixture.context.database
    let words = (0..<300).map { "word\($0 * 7_919 % 5_000)" }.joined(separator: " ")
    for index in 0..<5_000 {
        try database.moments.insert(
            Moment(
                timestamp: fixture.start.addingTimeInterval(-10_000 - Double(index) * 20),
                appName: "Notes",
                bundleID: "test.notes",
                windowTitle: "Page \(index)",
                text: words + " \(index)",
                source: .accessibility
            )
        )
    }
    var shown: [SearchPictures.Shown] = []
    for index in 0..<80 {
        let at = Double(index * 30)
        let item = try fixture.moment(at)
        try fixture.frameRows([at])
        let time = fixture.start.addingTimeInterval(at)
        let frame = try #require(
            try database.video.frames(from: time, to: time.addingTimeInterval(1)).first
        )
        shown.append(SearchPictures.Shown(item: item, frame: frame))
    }
    let saved = shown
    let reader = SearchPictureReader(context: fixture.context)
    let marks = fixture.context.dataDirectory.appendingPathComponent("discarded-video")
    var lines: [String] = []

    func measure(_ name: String, _ count: Int, rounds: Int = 200) async {
        let rows = Array(saved.prefix(count))
        #expect(await reader.areSaved(rows).allSatisfy { $0 })
        let cpu = processSeconds()
        let clock = ContinuousClock.now
        for _ in 0..<rounds { _ = await reader.areSaved(rows) }
        let wall = (ContinuousClock.now - clock) / .milliseconds(1) / Double(rounds)
        let round = (processSeconds() - cpu) * 1_000 / Double(rounds)
        lines.append(
            String(
                format: "%@ %d pictures: %.2f ms CPU, %.2f ms waiting a round, %.2f%% of a core",
                name,
                count,
                round,
                wall,
                round * 2 / 10
            )
        )
    }

    for count in [8, 20, 80] { await measure("no folder", count) }
    try FileManager.default.createDirectory(at: marks, withIntermediateDirectories: true)
    for count in [8, 20, 80] { await measure("empty folder", count) }
    for _ in 0..<20 {
        let marker = marks.appendingPathComponent("2027-01-15.\(UUID().uuidString)")
        try Data().write(to: marker)
    }
    for count in [8, 20, 80] { await measure("20 markers", count) }

    let cpu = processSeconds()
    try await Task.sleep(for: .seconds(20))
    let idle = (processSeconds() - cpu) / 20 * 100
    let pictures = SearchPictures(
        load: { item in
            guard let row = saved.first(where: { $0.item.time == item.time }),
                let image = CGContext(
                    data: nil,
                    width: 144,
                    height: 90,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )?.makeImage()
            else { return nil }
            return SearchPictures.Picture(image: image, frame: row.frame)
        },
        check: { await reader.areSaved($0) },
        allowed: { true }
    )
    for count in [20, 80] {
        pictures.want(saved.prefix(count).map(\.item))
        await pictures.settled()
        let before = processSeconds()
        try await Task.sleep(for: .seconds(20))
        let used = (processSeconds() - before) / 20 * 100
        lines.append(
            String(
                format: "real timer, 20 markers, %d pictures: %.2f%% of a core, %.2f%% without",
                count,
                used,
                idle
            )
        )
    }
    pictures.clear()
    Issue.record("COST | \(lines.joined(separator: " | "))")
    for line in lines { Issue.record("COST \(line)") }
}
