import Foundation
import RecallCore
import RecallDigest
import RecallEmbeddings
import RecallKit
import RecallStorage

actor TimedGenerator: DigestGenerating {
    let inner: any DigestGenerating
    private(set) var generations: [DigestGeneration] = []

    init(inner: any DigestGenerating) {
        self.inner = inner
    }

    func generate(_ prompt: DigestPrompt) async throws -> DigestGeneration {
        let generation = try await inner.generate(prompt)
        generations.append(generation)
        return generation
    }

    func stop() async {
        await inner.stop()
    }
}

enum OriginalDay {
    static let day = "2026-12-11"

    static let windows: [(hour: Int, minute: Int, app: String, title: String)] = [
        (8, 50, "Mail", "Inbox (12) - Fair committee"),
        (9, 5, "Xcode", "PlanterKit: SeedOrder.swift"),
        (9, 20, "Safari", "Pull request 41: Fix seed order totals - planter-kit"),
        (9, 40, "Xcode", "PlanterKit: SeedOrderTests.swift"),
        (10, 0, "Zoom", "Weekly fair planning"),
        (10, 45, "Numbers", "Fair budget 2027"),
        (11, 10, "Safari", "Hall hire prices - Riverside Community Hall"),
        (11, 30, "Notes", "Stall layout ideas"),
        (13, 15, "Xcode", "PlanterKit: InvoiceView.swift"),
        (13, 40, "Terminal", "swift test - planter-kit"),
        (14, 5, "Safari", "Issue 52: Invoice rounding is off by one cent - planter-kit"),
        (15, 0, "FaceTime", "Priya Shah"),
        (15, 30, "Pages", "Volunteer letter draft"),
        (16, 20, "Mail", "Re: Printer quote for fair map"),
        (17, 0, "Safari", "Seed catalogue spring 2027"),
    ]

    static let speech: [(hour: Int, minute: Int, speaker: String, text: String)] = [
        (10, 2, "Sam", "Morning. Main thing today is the stall layout and the hall booking."),
        (10, 4, "Me", "I can send the layout draft by Monday once the budget is settled."),
        (10, 9, "Sam", "The hall wants a deposit of two hundred by the twentieth."),
        (10, 12, "Me", "Okay, I will ask the treasurer to pay the deposit this week."),
        (10, 20, "Sam", "Can you also chase the printer for the map quote?"),
        (10, 21, "Me", "Yes, I will email them this afternoon."),
        (15, 1, "Priya", "I looked at the invoice bug, it is the rounding in the tax line."),
        (15, 4, "Me", "Right, I saw that in the tests this morning, I will fix it tomorrow."),
        (15, 8, "Priya", "Then we can ship version 1.3 on Wednesday."),
    ]
}

struct Fixture: Sendable {
    let day: String
    let windows: [(hour: Int, minute: Int, app: String, title: String)]
    let speech: [(hour: Int, minute: Int, speaker: String, text: String)]

    func date(hour: Int, minute: Int) -> Date {
        let start = DigestDay.interval(of: day)?.start ?? Date()
        return start.addingTimeInterval(Double(hour * 3_600 + minute * 60))
    }

    func fill(_ database: RecallDatabase) throws {
        for window in windows {
            try database.moments.insert(
                Moment(
                    timestamp: date(hour: window.hour, minute: window.minute),
                    appName: window.app,
                    bundleID: "com.example.\(window.app.lowercased())",
                    windowTitle: window.title,
                    text: "made up screen text",
                    source: .accessibility
                )
            )
        }
        for line in speech {
            let start = date(hour: line.hour, minute: line.minute)
            try database.transcripts.insert(
                TranscriptRecord(
                    stream: line.speaker == "Me" ? .mic : .system,
                    startedAt: start,
                    endedAt: start.addingTimeInterval(5),
                    speaker: line.speaker,
                    text: line.text
                )
            )
        }
    }
}

func option(_ name: String) -> String? {
    let arguments = CommandLine.arguments
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else {
        return nil
    }
    return arguments[index + 1]
}

let caseArgument = CommandLine.arguments.contains("--case") ? option("--case") : "1"
guard let caseArgument, let number = Int(caseArgument), (1...Fixture.cases.count).contains(number)
else {
    print("--case requires a number from 1 to \(Fixture.cases.count)")
    exit(2)
}
let fixture = Fixture.cases[number - 1]

guard let output = option("--out") else {
    print(
        "usage: RecallDigestBench --out DIR [--case 1-10] "
            + "[--models DIR --worker FILE | --print-request]"
    )
    exit(2)
}
let directory = URL(fileURLWithPath: output, isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
let data = directory.appendingPathComponent("data", isDirectory: true)
do {
    try FileManager.default.createDirectory(
        at: data,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
    )
} catch {
    print("Could not create a fresh data folder. Choose a new --out directory.")
    exit(2)
}
let database = try RecallDatabase.open(in: data, keyStore: InMemoryKeyStore())
let mediaKey = DatabaseKey.random()
try fixture.fill(database)

if CommandLine.arguments.contains("--print-request") {
    guard let interval = DigestDay.interval(of: fixture.day) else { exit(2) }
    let speech = try database.transcripts.segments(
        from: interval.start,
        to: interval.end,
        withTextOnly: true
    )
    if let prompt = DigestEvidence(transcripts: speech, calendar: .current).prompt(day: fixture.day)
    {
        print(try DigestWorkerLine.encode(prompt))
    } else {
        print(#"{"generation":false,"reason":"No eligible speech"}"#)
    }
    exit(0)
}

guard let models = option("--models"), let worker = option("--worker") else {
    print("--models and --worker are needed for a real run")
    exit(2)
}
let model = DigestModel.standard
let folder = ModelFolder(root: URL(fileURLWithPath: models))
guard model.isDownloaded(in: folder) else {
    print("The model is not in \(models)")
    exit(1)
}
let generator = TimedGenerator(
    inner: WorkerDigestGenerator(
        executable: URL(fileURLWithPath: worker),
        modelFile: model.fileURL(in: folder),
        contextTokens: model.contextTokens
    )
)
let writer = DigestWriter(
    database: database,
    folder: DigestFolder(
        dataDirectory: data,
        files: LazyMediaFiles { try EncryptedFileStore(dataDirectory: data, key: mediaKey) }
    ),
    generator: generator
)
let started = Date()
do {
    let outcome = try await writer.write(day: fixture.day, force: true)
    let seconds = Date().timeIntervalSince(started)
    await generator.stop()
    if case .written = outcome {
        let files = LazyMediaFiles { try EncryptedFileStore(dataDirectory: data, key: mediaKey) }
        print(try DigestFolder(dataDirectory: data, files: files).read(day: fixture.day) ?? "")
    }
    for generation in await generator.generations {
        print(
            String(
                format:
                    "load %.1f s, prompt %d tokens in %.1f s, answer %d tokens in %.1f s, "
                    + "total %.1f s, stopped at limit %@, trimmed %d characters",
                generation.loadSeconds,
                generation.promptTokens,
                generation.promptSeconds,
                generation.generatedTokens,
                generation.generateSeconds,
                seconds,
                generation.stoppedAtLimit ? "yes" : "no",
                generation.trimmedCharacters
            )
        )
    }
} catch {
    await generator.stop()
    for generation in await generator.generations {
        print("raw answer: \(generation.text)")
    }
    print("failed: \(error)")
    exit(1)
}
