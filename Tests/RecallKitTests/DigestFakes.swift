import Foundation
import RecallCore
import RecallDigest
import RecallKit
import RecallStorage

actor FakeDigestGenerator: DigestGenerating {
    var answers: [String]
    var stoppedAtLimit = false
    var blocks = false
    var onGenerate: (@Sendable () -> Void)?
    private(set) var prompts: [DigestPrompt] = []
    private(set) var stops = 0
    private var callWaiters: [CheckedContinuation<Void, Never>] = []
    private var gate: CheckedContinuation<Void, Never>?

    init(answers: [String]) {
        self.answers = answers
    }

    func generate(_ prompt: DigestPrompt) async throws -> DigestGeneration {
        prompts.append(prompt)
        onGenerate?()
        for waiter in callWaiters { waiter.resume() }
        callWaiters = []
        if blocks {
            await withCheckedContinuation { gate = $0 }
        }
        let text = answers.isEmpty ? "" : answers.removeFirst()
        if text == "crash" {
            throw DigestFailure.worker("it crashed (signal 11, Segmentation fault: 11)")
        }
        if text == "stopped" {
            throw DigestFailure.stopped
        }
        return DigestGeneration(text: text, stoppedAtLimit: stoppedAtLimit)
    }

    func stop() {
        stops += 1
    }

    func setBlocks() { blocks = true }

    func setOnGenerate(_ hook: @escaping @Sendable () -> Void) { onGenerate = hook }

    func waitForCall() async {
        guard prompts.isEmpty else { return }
        await withCheckedContinuation { callWaiters.append($0) }
    }

    func release() {
        gate?.resume()
        gate = nil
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
    let files: LazyMediaFiles
    let plainFolder: URL?

    init(plainCopies: Bool = false) throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-digest-tests-\(UUID().uuidString)")
        self.folder = folder
        database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        let key = DatabaseKey.random()
        files = LazyMediaFiles { try EncryptedFileStore(dataDirectory: folder, key: key) }
        plainFolder = plainCopies ? folder.appendingPathComponent("plain-copies") : nil
        if let plainFolder {
            let settings = UserSettings(
                digest: DigestSettings(enabled: true, plainTextFolder: plainFolder.path)
            )
            try JSONEncoder().encode(settings).write(to: ConfigFile.url(in: folder))
        }
    }

    var digests: DigestFolder {
        DigestFolder(
            dataDirectory: folder,
            calendar: digestCalendar,
            files: files,
            plainFolder: plainFolder
        )
    }

    var deleter: RecentDeleter {
        RecentDeleter(
            database: database,
            mediaFolder: MediaFolder(dataDirectory: folder),
            calendar: digestCalendar
        )
    }

    func job(
        _ generator: any DigestGenerating,
        hour: Int = 3,
        shouldStop: @escaping @Sendable () -> Bool = { false }
    ) -> DigestJob {
        DigestJob(
            dataDirectory: folder,
            database: database,
            folder: digests,
            generator: generator,
            schedule: DigestSchedule(hour: hour, calendar: digestCalendar),
            shouldStop: shouldStop
        )
    }

    func text(of day: String) throws -> String? {
        try digests.read(day: day)
    }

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
