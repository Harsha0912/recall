import Foundation
import RecallCore
import RecallStorage

// A small program the tests start several times at once, to prove that
// two Recall processes opening the same data folder never lose data.
// Tests only: nothing ships it, and it never touches the Keychain.
//
//     RecallTestHelper open-database <data folder> <keys folder> <go file>
//     RecallTestHelper open-media    <data folder> <keys folder> <go file>
//
// <keys folder> holds a FileKeyStore. Every copy waits until <go file>
// exists, so they all start together. Each prints `ok` or `error: ...`.
//
// RECALL_TEST_KEY_PAUSE (seconds) makes every copy wait after it finds no
// key, so all of them reach the "make a new key" step before any saves one.
// RECALL_TEST_KEY_OVERWRITE=1 makes saving replace an existing key.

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
        // Open the way the app does, then save one moment with this key.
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
        // Encrypt one small file with the key this process ended up with.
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
