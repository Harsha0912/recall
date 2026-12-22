import Foundation
import RecallCore
import RecallStorage

let arguments = CommandLine.arguments
guard arguments.count == 5 else {
    print("usage: RecallTestHelper <command> <data folder> <keys folder> <go file>")
    exit(2)
}
let environment = ProcessInfo.processInfo.environment
let dataDirectory = URL(fileURLWithPath: arguments[2])
let keyStore = FileKeyStore(
    folder: URL(fileURLWithPath: arguments[3]),
    pauseAfterMissingRead: Double(environment["RECALL_TEST_KEY_PAUSE"] ?? "") ?? 0,
    overwrites: environment["RECALL_TEST_KEY_OVERWRITE"] == "1"
)
let goFile = arguments[4]

while !FileManager.default.fileExists(atPath: goFile) {
    usleep(1_000)
}

do {
    switch arguments[1] {
    case "open-database":
        let busy = Int32(environment["RECALL_TEST_UPGRADE_BUSY_MS"] ?? "") ?? 5_000
        let database = try RecallDatabase.open(
            in: dataDirectory,
            keyStore: keyStore,
            upgrade: DatabaseUpgrade(busyMilliseconds: busy)
        )
        try database.moments.insert(
            Moment(
                timestamp: Date(),
                appName: "Helper",
                bundleID: "helper",
                windowTitle: "pid \(getpid())",
                url: nil,
                text: "written by \(getpid())",
                source: .accessibility
            )
        )
    case "open-media":
        let files = try EncryptedFileStore.open(in: dataDirectory, keyStore: keyStore)
        _ = try files.write(
            Data("written by \(getpid())".utf8),
            kind: .audio,
            startedAt: Date(),
            fileExtension: "txt"
        )
    case "save-notes-until-killed":
        let database = try RecallDatabase.open(in: dataDirectory, keyStore: keyStore)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var note = MeetingNote(
            id: "killed",
            app: "webex",
            start: start,
            end: start + 60,
            createdAt: start + 60,
            editedAt: start + 60
        )
        let lifetime = Double(environment["RECALL_TEST_KILL_AFTER"] ?? "") ?? 0.05
        for round in 1...1_000_000 {
            note.title = "\(round)"
            note.content.notes = String(repeating: "\(round) ", count: 2_000)
            _ = try database.meetingNotes.save(note, isStored: round > 1)
            if round == 1 {
                DispatchQueue.global().asyncAfter(deadline: .now() + lifetime) {
                    kill(getpid(), SIGKILL)
                }
            }
        }
    case "open-many-databases":
        openManyDatabasesAtOnce(in: dataDirectory, count: 16)
    case "pause-often":
        print(changeOften(in: dataDirectory, \.paused, stopsAt: true))
    case "call-mode-often":
        print(changeOften(in: dataDirectory, \.callMode, stopsAt: false))
    case "hold-control-lock":
        try holdControlLock(in: dataDirectory)
    case "delete-recent":
        try deleteRecent(in: dataDirectory, keyStore: keyStore, environment: environment)
    case "clean-up":
        try cleanUp(in: dataDirectory, keyStore: keyStore, environment: environment)
    default:
        print("error: unknown command \(arguments[1])")
        exit(2)
    }
    print("ok")
} catch {
    print("error: \(error)")
    exit(1)
}
