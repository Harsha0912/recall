import Foundation
import RecallCore
import Testing

@testable import RecallStorage

struct PrivateWindowNoteTests {
    private func open() throws -> (URL, RecallDatabase, PrivateWindowNote) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-private-note-\(UUID().uuidString)")
        let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        return (folder, database, PrivateWindowNote(dataDirectory: folder))
    }

    @Test func aClockMovedBackNeverOpensEarlierFrames() throws {
        let (folder, database, note) = try open()
        defer { try? FileManager.default.removeItem(at: folder) }
        let recorded = Date(timeIntervalSince1970: 1_800_000_000)
        let segment = try database.video.insertSegment(
            VideoSegment(
                displayID: 2,
                file: "media/video/generated.mov.enc",
                startedAt: recorded.addingTimeInterval(-10),
                endedAt: recorded.addingTimeInterval(10),
                bytes: 10,
                width: 320,
                height: 192
            )
        )
        try database.video.insertFrame(
            FrameRecord(
                capturedAt: recorded,
                displayID: 2,
                videoSegmentID: try #require(segment.id),
                offsetMilliseconds: 10_000,
                momentRowID: nil
            )
        )
        try note.recordingStarts(
            privateWindows: false,
            at: recorded.addingTimeInterval(-3_600),
            in: database
        )
        #expect(try #require(note.offSince) > recorded)
    }

    @Test func aDamagedNoteCountsAsNone() throws {
        let (folder, database, note) = try open()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(PrivateWindowNote.fileName)
        let now = Date(timeIntervalSince1970: 1_800_000_000.25)
        let whole = PrivateWindowNote.data(for: now)
        try whole.write(to: url)
        #expect(note.offSince == now)
        let text = String(decoding: whole, as: UTF8.self)
        let edited = [
            "yesterday", "nan", "inf", "12 34", "1800", "18", "-5", "0x1p3", "1e3", text + text,
            text + "\n", " " + text, text.replacingOccurrences(of: "1800000000.25", with: "1800"),
            text.replacingOccurrences(of: ".25 end", with: " end"),
            text.replacingOccurrences(of: "1800000000.25", with: "1.80000000025e9"),
        ].map { Data($0.utf8) }
        let shortened = (0..<whole.count).flatMap { [whole.prefix($0), whole.dropFirst($0 + 1)] }
        for damaged in edited + shortened.map({ Data($0) }) {
            try damaged.write(to: url)
            #expect(note.offSince == nil, "\(String(decoding: damaged, as: UTF8.self))")
        }
        let later = now.addingTimeInterval(60)
        try note.recordingStarts(privateWindows: false, at: later, in: database)
        #expect(note.offSince == later)
    }

    @Test func anImpossibleTimeCountsAsNone() throws {
        let (folder, database, note) = try open()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(PrivateWindowNote.fileName)
        let earliest = PrivateWindowNote.earliest
        let times = [
            Date.distantPast, Date(timeIntervalSince1970: 0), Date(timeIntervalSince1970: 1_800),
            earliest.addingTimeInterval(-1),
        ]
        for time in times {
            try PrivateWindowNote.data(for: time).write(to: url)
            #expect(note.offSince == nil, "\(time)")
        }
        try note.recordingStarts(
            privateWindows: false,
            at: Date(timeIntervalSince1970: 0),
            in: database
        )
        #expect(note.offSince == earliest)
    }

    @Test func aNoteThatCannotBeWrittenStaysAbsent() throws {
        let (folder, database, _) = try open()
        defer { try? FileManager.default.removeItem(at: folder) }
        let missing = PrivateWindowNote(dataDirectory: folder.appendingPathComponent("missing"))
        try missing.recordingStarts(privateWindows: false, at: Date(), in: database)
        #expect(missing.offSince == nil)
    }

    @Test func restoringABackupRemovesTheNote() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: Date(timeIntervalSince1970: 1_800_000_000))
        let new = old.newMac()
        try FileManager.default.createDirectory(at: new.folder, withIntermediateDirectories: true)
        try PrivateWindowNote.data(for: PrivateWindowNote.earliest).write(
            to: new.folder.appendingPathComponent(PrivateWindowNote.fileName)
        )
        let note = PrivateWindowNote(dataDirectory: new.folder)
        #expect(note.offSince != nil)
        _ = try await new.restore(from: old.store).run(code: old.code)
        #expect(note.offSince == nil)
    }
}
