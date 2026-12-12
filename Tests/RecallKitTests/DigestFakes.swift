import Foundation
import RecallCore
import RecallDigest
import RecallKit
import RecallStorage

actor FakeDigestGenerator: DigestGenerating {
    var answers: [String]
    var stoppedAtLimit = false
    private(set) var prompts: [DigestPrompt] = []
    private(set) var stops = 0

    init(answers: [String]) {
        self.answers = answers
    }

    func generate(_ prompt: DigestPrompt) async throws -> DigestGeneration {
        prompts.append(prompt)
        let text = answers.isEmpty ? "" : answers.removeFirst()
        if text == "crash" {
            throw DigestFailure.worker("it crashed (signal 11, Segmentation fault: 11)")
        }
        return DigestGeneration(text: text, stoppedAtLimit: stoppedAtLimit)
    }

    func stop() {
        stops += 1
    }
}

let goodDigestAnswer = """
    {"summary": "Planned the garden fair and fixed the ticket page.", \
    "projects": [{"name": "Garden fair", "notes": ["Wrote the volunteer list"]}], \
    "conversations": ["Talked with Sam about the stall plan"], \
    "openLoops": ["Send the map to the printer"]}
    """

let digestCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
}()

struct DigestFixture {
    let folder: URL
    let database: RecallDatabase

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-digest-tests-\(UUID().uuidString)")
        database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    }

    var digests: DigestFolder { DigestFolder(dataDirectory: folder, calendar: digestCalendar) }

    static func date(_ day: String, hour: Int, minute: Int = 0) -> Date {
        let start = DigestDay.interval(of: day, in: digestCalendar)?.start ?? .distantPast
        return start.addingTimeInterval(Double(hour * 3_600 + minute * 60))
    }

    func addMoment(_ day: String, hour: Int, app: String = "Notes", title: String = "Fair plan")
        throws
    {
        try database.moments.insert(
            Moment(
                timestamp: Self.date(day, hour: hour),
                appName: app,
                bundleID: "com.example.\(app)",
                windowTitle: title,
                text: "made up text",
                source: .accessibility
            )
        )
    }

    func addSpeech(_ day: String, hour: Int, text: String) throws {
        let start = Self.date(day, hour: hour, minute: 5)
        try database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: start,
                endedAt: start.addingTimeInterval(4),
                speaker: "Sam",
                text: text
            )
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: folder)
    }
}
