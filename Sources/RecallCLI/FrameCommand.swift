import ArgumentParser
import Foundation
import RecallKit
import RecallScreen
import RecallStorage

struct FrameCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "frame",
        abstract: "Save the recorded screen at a time, or for a moment, as a PNG."
    )

    @OptionGroup var data: DataOptions

    @Option(help: "A time: \"2026-11-28 14:03:05\" (as search prints it), 10m, 2h or today.")
    var at: String?

    enum MomentID: ExpressibleByArgument {
        case uuid(UUID)
        case row(Int64)

        init?(argument: String) {
            if let id = UUID(uuidString: argument) {
                self = .uuid(id)
            } else if let rowID = Int64(argument) {
                self = .row(rowID)
            } else {
                return nil
            }
        }
    }

    @Option(
        help:
            "A screen moment UUID from search --json or a numeric row ID. Uses the first linked frame."
    )
    var moment: MomentID?

    @Option(help: "Only this display (a display ID). Defaults to any display.")
    var display: UInt32?

    @Option(help: "Where to write the PNG.")
    var out: String

    func validate() throws {
        if (at == nil) == (moment == nil) {
            throw ValidationError("Pass either --at <time> or --moment <id>.")
        }
    }

    func run() throws {
        guard let database = try RecallDatabase.openExisting(in: data.directory) else {
            print("No recordings yet.")
            return
        }
        guard let frame = try findFrame(in: database) else {
            print("No video frame found. Is the visual record on, with Screen Recording allowed?")
            throw ExitCode.failure
        }
        let reader = FrameReader(
            database: database,
            files: try EncryptedFileStore.open(in: data.directory)
        )
        let image = try RunLoopWait.run { try await reader.image(of: frame) }
        let output = URL(fileURLWithPath: out)
        try FrameReader.writePNG(image, to: output)
        print("Saved the frame from \(FrameTime.text(for: frame.capturedAt)) to \(output.path)")
    }

    func findFrame(in database: RecallDatabase) throws -> FrameRecord? {
        if let moment {
            let rowID: Int64
            switch moment {
            case .uuid(let id):
                guard let row = try database.moments.rowID(for: id) else { return nil }
                rowID = row
            case .row(let row):
                rowID = row
            }
            return try database.video.frames(forMomentRowID: rowID)
                .first { display == nil || $0.displayID == display }
        }
        guard let at, let date = FrameTime.date(from: at) else {
            throw ValidationError("Cannot read --at \(at ?? ""). Try \"2026-11-28 14:03:05\".")
        }
        return try database.video.frame(nearest: date, displayID: display)
    }
}

enum FrameTime {
    static func date(from text: String) -> Date? {
        SinceParser.date(from: text)
    }

    static func text(for date: Date) -> String {
        formatter.string(from: date)
    }

    private static var formatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = SinceParser.displayFormat
        return formatter
    }
}
