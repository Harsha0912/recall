import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallCLI

@Test func frameRejectsMalformedMomentID() {
    #expect(throws: (any Error).self) {
        try FrameCommand.parse(["--moment", "123-invalid", "--out", "frame.png"])
    }
}

@Test func frameFindsLinkedDisplayBySearchUUIDOrRowID() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try RecallDatabase(
        databaseURL: directory.appendingPathComponent("test.db"),
        keyStore: InMemoryKeyStore()
    )
    let time = Date(timeIntervalSince1970: 1000)
    let moment = Moment(
        timestamp: time,
        appName: "Notes",
        bundleID: "test.notes",
        windowTitle: "",
        text: "needle",
        source: .accessibility
    )
    try database.moments.insert(moment)
    let rowID = try #require(try database.moments.rowID(atOrBefore: time))
    var other = moment
    other.id = UUID()
    try database.moments.insert(other)
    let segment = try database.video.insertSegment(
        VideoSegment(
            displayID: 2,
            file: "video.mov.enc",
            startedAt: time,
            endedAt: time.addingTimeInterval(10),
            bytes: 10,
            width: 4,
            height: 3
        )
    )
    let frame = try database.video.insertFrame(
        FrameRecord(
            capturedAt: time,
            displayID: 2,
            videoSegmentID: try #require(segment.id),
            offsetMilliseconds: 0,
            momentRowID: rowID
        )
    )

    func find(_ id: String, display: String = "2") throws -> FrameRecord? {
        let command = try FrameCommand.parse([
            "--moment", id, "--display", display, "--out", "frame.png",
        ])
        return try command.findFrame(in: database)
    }

    struct Hit: Decodable { let id: String }
    let item = SearchItem(source: .screen(moment), snippet: "needle", score: 1, foundBy: [.keyword])
    let json = try SearchItemFormatter.json(SearchResponse(items: [item], mode: .keyword))
    let hits = try JSONDecoder().decode([Hit].self, from: Data(json.utf8))
    let searchID = try #require(hits.first?.id)
    #expect(try find(searchID) == frame)
    #expect(try find(String(rowID)) == frame)
    #expect(try find(searchID, display: "1") == nil)
    #expect(try find(other.id.uuidString) == nil)
    #expect(try find(UUID().uuidString) == nil)
}
