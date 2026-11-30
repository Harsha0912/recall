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
        let database = try RecallDatabase.open(in: dataDirectory, keyStore: keyStore)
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
    default:
        print("error: unknown command \(arguments[1])")
        exit(2)
    }
    print("ok")
} catch {
    print("error: \(error)")
    exit(1)
}
