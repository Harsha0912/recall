import ArgumentParser
import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallCLI

private struct Pictures {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let database: RecallDatabase

    init(_ times: [(String, UInt32)]) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        database = try RecallDatabase(
            databaseURL: folder.appendingPathComponent("test.db"),
            keyStore: InMemoryKeyStore()
        )
        for (time, display) in times {
            let date = try #require(FrameTime.date(from: time))
            let segment = try database.video.insertSegment(
                VideoSegment(
                    displayID: display,
                    file: "\(UUID().uuidString).mov.enc",
                    startedAt: date,
                    endedAt: date.addingTimeInterval(10),
                    bytes: 10,
                    width: 4,
                    height: 3
                )
            )
            _ = try database.video.insertFrame(
                FrameRecord(
                    capturedAt: date,
                    displayID: display,
                    videoSegmentID: try #require(segment.id),
                    offsetMilliseconds: 0
                )
            )
        }
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }

    func find(_ arguments: String...) throws -> String? {
        let command = try FrameCommand.parse(arguments + ["--out", "frame.png"])
        return try command.findFrame(in: database).map { FrameTime.text(for: $0.capturedAt) }
    }

    func refusal(_ arguments: String...) -> String {
        do {
            let command = try FrameCommand.parse(arguments + ["--out", "frame.png"])
            return "saved \(String(describing: try command.findFrame(in: database)))"
        } catch {
            return "\(error)"
        }
    }
}

@Test func frameRefusesAPictureFromAnotherDayAndNamesTheNearestOne() throws {
    let pictures = try Pictures([("2026-11-28 10:55:00", 1), ("2026-11-29 10:55:00", 1)])
    defer { pictures.remove() }
    #expect(
        pictures.refusal("--at", "2026-11-27 10:10")
            == "No picture within 10 minutes of 2026-11-27 10:10:00, so nothing was saved. "
            + "The nearest one is from 2026-11-28 10:55:00. "
            + "To save that one, use --at \"2026-11-28 10:55:00\"."
    )
    #expect(try pictures.find("--at", "2026-11-28 10:55:00") == "2026-11-28 10:55:00")
}

@Test func frameTakesAPictureUpToTenMinutesEitherSide() throws {
    let pictures = try Pictures([("2026-11-28 10:00:00", 1)])
    defer { pictures.remove() }
    #expect(try pictures.find("--at", "2026-11-28 09:50:00") == "2026-11-28 10:00:00")
    #expect(try pictures.find("--at", "2026-11-28 10:10:00") == "2026-11-28 10:00:00")
    #expect(pictures.refusal("--at", "2026-11-28 09:49:59").hasPrefix("No picture within"))
    #expect(pictures.refusal("--at", "2026-11-28 10:10:01").hasPrefix("No picture within"))
}

@Test func frameMeasuresTheDistanceOnTheChosenDisplay() throws {
    let pictures = try Pictures([("2026-11-28 10:00:00", 1), ("2026-11-28 12:00:00", 2)])
    defer { pictures.remove() }
    #expect(try pictures.find("--at", "2026-11-28 10:00:00") == "2026-11-28 10:00:00")
    let refusal = pictures.refusal("--at", "2026-11-28 10:00:00", "--display", "2")
    #expect(refusal.contains("The nearest one is from 2026-11-28 12:00:00."))
    #expect(refusal.hasSuffix("use --at \"2026-11-28 12:00:00\" --display 2."))
}

@Test func frameFindsNothingInAHistoryWithoutPictures() throws {
    let pictures = try Pictures([])
    defer { pictures.remove() }
    #expect(try pictures.find("--at", "2026-11-28 10:00:00") == nil)
}

@Test func frameExitsWithAnErrorBeforeSavingAnything() throws {
    let pictures = try Pictures([("2026-11-28 10:00:00", 1)])
    defer { pictures.remove() }
    let far = try FrameCommand.parse(["--at", "2026-11-28 14:00:00", "--out", "frame.png"])
    #expect(throws: ExitCode.failure) { try far.frameToSave(in: pictures.database) }

    let empty = pictures.folder.appendingPathComponent("empty")
    let out = pictures.folder.appendingPathComponent("frame.png")
    let none = try FrameCommand.parse([
        "--at", "10m", "--out", out.path, "--data-dir", empty.path,
    ])
    #expect(throws: ExitCode.failure) { try none.run() }
    #expect(!FileManager.default.fileExists(atPath: out.path))
}

private let repeatedHour = (0..<8_784).lazy
    .map { Date(timeIntervalSince1970: 1_767_225_600 + Double($0) * 3_600) }
    .first { FrameTime.date(from: FrameTime.text(for: $0)) != $0 }

@Test(.enabled(if: repeatedHour != nil))
func frameSuggestsNoTimeThatWouldBeReadAsAnotherHour() throws {
    let nearest = try #require(repeatedHour)
    let error = FrameTooFar(wanted: nearest.addingTimeInterval(86_400), nearest: nearest)
    #expect(error.description.contains("The nearest one is from"))
    #expect(!error.description.contains("use --at"))
}
