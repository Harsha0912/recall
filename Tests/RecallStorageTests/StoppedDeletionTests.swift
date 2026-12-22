import Foundation
import RecallCore
import RecallProcessTestSupport
import Testing

@testable import RecallStorage

private struct FolderKeyStore: KeyStore {
    let folder: URL

    func readKey(named name: KeyName) throws -> Data? {
        try? Data(contentsOf: folder.appendingPathComponent(name.rawValue))
    }

    func addKey(_ key: Data, named name: KeyName) throws -> Bool {
        try key.write(
            to: folder.appendingPathComponent(name.rawValue),
            options: .withoutOverwriting
        )
        return true
    }
}

private struct Letters {
    var state: UInt64

    mutating func word() -> String {
        String(
            (0..<16).map { _ -> Character in
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return Array("bcdfghjklmnpqrtvwxz")[Int((state >> 33) % 19)]
            }
        )
    }
}

private struct History {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let old = 40
    static let recent = 20
    static let kept = 300
    static let built = Result { try build() }

    let root: URL
    var words: [String: String]
    var files: [String: String]

    var folder: URL { root.appendingPathComponent("data") }
    var keyStore: FolderKeyStore { FolderKeyStore(folder: root.appendingPathComponent("keys")) }
    var race: ProcessRace {
        ProcessRace(
            dataDirectory: folder,
            keysFolder: keyStore.folder,
            environment: ["RECALL_TEST_NOW": "\(Self.now.timeIntervalSince1970)"]
        )
    }

    func open() throws -> RecallDatabase { try RecallDatabase.open(in: folder, keyStore: keyStore) }

    func remove() { try? FileManager.default.removeItem(at: root) }

    static func copy() throws -> History {
        var history = try built.get()
        let root = try makeTemporaryFolder("stopped-deletion")
        for name in ["data", "keys"] {
            try FileManager.default.copyItem(
                at: history.root.appendingPathComponent(name),
                to: root.appendingPathComponent(name)
            )
        }
        history = History(root: root, words: history.words, files: history.files)
        return history
    }

    private static func build() throws -> History {
        let root = try makeTemporaryFolder("stopped-deletion-base")
        var history = History(root: root, words: [:], files: [:])
        atexit {
            if let base = try? History.built.get() { base.remove() }
        }
        for folder in [history.folder, history.keyStore.folder] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let database = try history.open()
        let media = try EncryptedFileStore.open(in: history.folder, keyStore: history.keyStore)
        var letters = Letters(state: 4_711)
        for index in 0..<kept {
            let words = (0..<400).map { _ in letters.word() }
            try save(
                "kept\(index)",
                words,
                at: now.addingTimeInterval(-86_400 - Double(index) * 600),
                in: database
            )
        }
        for (kind, count, start) in [("old", old, -100 * 86_400.0), ("recent", recent, -500)] {
            for index in 0..<count {
                let words = (0..<60).map { _ in letters.word() }
                let title = "\(kind)\(index)"
                history.words[title] = String(words[30].suffix(10))
                try save(
                    title,
                    words,
                    at: now.addingTimeInterval(start + Double(index)),
                    in: database
                )
            }
            let shown = now.addingTimeInterval(start)
            let file = try media.write(
                Data(repeating: 7, count: 400),
                kind: .video,
                startedAt: shown,
                fileExtension: "mp4"
            )
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
                ofItemAtPath: history.folder.appendingPathComponent(file).path
            )
            _ = try database.video.insertSegment(
                VideoSegment(
                    displayID: 1,
                    file: file,
                    startedAt: shown,
                    endedAt: shown.addingTimeInterval(5),
                    bytes: 400,
                    width: 2,
                    height: 2
                )
            )
            history.files[kind] = file
        }
        return history
    }

    private static func save(
        _ title: String,
        _ words: [String],
        at date: Date,
        in database: RecallDatabase
    ) throws {
        try database.moments.insert(
            Moment(
                timestamp: date,
                appName: "Notes",
                bundleID: "com.apple.Notes",
                windowTitle: title,
                text: words.joined(separator: " "),
                source: .accessibility
            )
        )
    }

    static func titles(_ database: RecallDatabase) throws -> Set<String> {
        let rows = try database.database.prepare("SELECT window_title FROM moments")
        var titles: Set<String> = []
        while try rows.step() { titles.insert(rows.string(at: 0) ?? "") }
        return titles
    }

    func stillWritten(_ titles: some Collection<String>) throws -> [String] {
        let scanner = PageScanner(key: try #require(try keyStore.readKey()))
        let titles = titles.sorted()
        let counts = try scanner.pageCounts(
            of: titles.compactMap { words[$0] },
            databaseURL: folder.appendingPathComponent(RecallDatabase.fileName)
        )
        return zip(titles, counts).filter { $0.1 > 0 }.map { $0.0 }
    }

    func hasFile(_ kind: String) -> Bool {
        guard let file = files[kind] else { return false }
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent(file).path)
    }
}

enum Deletion: String, CaseIterable, Sendable {
    case byHand = "delete-recent"
    case byCleanup = "clean-up"

    var kind: String { self == .byHand ? "recent" : "old" }
}

private func waitUpTo(_ seconds: Double, until isTrue: () throws -> Bool) rethrows -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if try isTrue() { return true }
        usleep(500)
    }
    return try isTrue()
}

private func startAndWaitForTheFirstRows(
    _ deletion: Deletion,
    in history: History
) throws -> Process {
    let reader = try history.open()
    let titles = try History.titles(reader).filter { $0.hasPrefix(deletion.kind) }.count
    let goFile = history.root.appendingPathComponent("go")
    FileManager.default.createFile(atPath: goFile.path, contents: nil)
    let process = Process()
    process.executableURL = try #require(ProcessRace.helperURL)
    process.arguments = [
        deletion.rawValue, history.folder.path, history.keyStore.folder.path, goFile.path,
    ]
    process.environment = ProcessInfo.processInfo.environment
        .merging(history.race.environment) { $1 }
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    let count = "SELECT count(*) FROM moments WHERE window_title LIKE '\(deletion.kind)%'"
    let hasBegun = try waitUpTo(120) {
        let rows = try reader.database.prepare(count)
        return try rows.step() && rows.int(at: 0) < titles
    }
    #expect(hasBegun)
    return process
}

private func checkNothingIsLeft(of deletion: Deletion, in history: History) async throws {
    let all = Set(history.words.keys)
    try await onOwnThread {
        let database = try history.open()
        let before = try History.titles(database)
        let recent = before.filter { $0.hasPrefix("recent") }.count
        #expect(recent == 0 || recent == History.recent)
        _ = try database.finishPendingPurge()
        #expect(!database.hasPendingPurge)
        #expect(try History.titles(database) == before)
        #expect(try history.stillWritten(all.subtracting(before)).isEmpty)
    }

    let outputs = try await history.race.run("clean-up", copies: 1)
    #expect(outputs == ["ok"])

    try await onOwnThread {
        let database = try history.open()
        let left = try History.titles(database)
        #expect(!database.hasPendingPurge)
        #expect(left.filter { $0.hasPrefix("kept") }.count == History.kept)
        #expect(left.filter { $0.hasPrefix("old") }.isEmpty)
        #expect(left.contains { $0.hasPrefix("recent") } == (deletion == .byCleanup))
        #expect(try history.stillWritten(all.subtracting(left)).isEmpty)
        #expect(!history.hasFile("old"))
        #expect(history.hasFile("recent") == (deletion == .byCleanup))
        for index in Schema.searchIndexes {
            try database.database.execute(
                "INSERT INTO \(index)(\(index), rank) VALUES ('integrity-check', 1)"
            )
        }
    }
}

extension ProcessRaceTests {
    @Test func theCheckSeesEveryWordBeforeItIsDeleted() async throws {
        try await onOwnThread {
            let history = try History.copy()
            defer { history.remove() }
            #expect(try history.stillWritten(history.words.keys).count == history.words.count)
            let scanner = PageScanner(key: try #require(try history.keyStore.readKey()))
            let counts = try scanner.pageCounts(
                of: Array(history.words.values),
                databaseURL: history.folder.appendingPathComponent(RecallDatabase.fileName)
            )
            #expect(counts.allSatisfy { $0 >= 2 })
        }
    }

    @Test(arguments: Deletion.allCases, [0, 30, 100, 250])
    func aDeletionKilledMidwayIsFinishedAtTheNextStart(
        _ deletion: Deletion,
        milliseconds: UInt32
    ) async throws {
        var wasMidway = false
        for _ in 0..<(milliseconds == 0 ? 5 : 1) where !wasMidway {
            let history = try await onOwnThread { try History.copy() }
            defer { history.remove() }
            wasMidway = try await onOwnThread {
                let process = try startAndWaitForTheFirstRows(deletion, in: history)
                usleep(milliseconds * 1_000)
                kill(process.processIdentifier, SIGKILL)
                let isDead = waitUpTo(60) { !process.isRunning }
                #expect(isDead)
                return try history.open().hasPendingPurge
            }
            try await checkNothingIsLeft(of: deletion, in: history)
        }
        if milliseconds == 0 { #expect(wasMidway) }
    }

    @Test(arguments: Deletion.allCases, [0, 60])
    func aDeletionPausedLikeSleepFinishesAfterwards(
        _ deletion: Deletion,
        milliseconds: UInt32
    ) async throws {
        try await onOwnThread {
            var wasMidway = false
            for _ in 0..<(milliseconds == 0 ? 5 : 1) where !wasMidway {
                let history = try History.copy()
                defer { history.remove() }
                let process = try startAndWaitForTheFirstRows(deletion, in: history)
                defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
                usleep(milliseconds * 1_000)
                kill(process.processIdentifier, SIGSTOP)
                Thread.sleep(forTimeInterval: 1.5)
                let note = history.folder.appendingPathComponent(RecallDatabase.fileName).path
                wasMidway = FileManager.default.fileExists(atPath: note + "-purge-pending")
                kill(process.processIdentifier, SIGCONT)
                let hasEnded = waitUpTo(120) { !process.isRunning }
                try #require(hasEnded)
                #expect(process.terminationStatus == 0)

                let database = try history.open()
                #expect(!database.hasPendingPurge)
                let left = try History.titles(database)
                #expect(left.filter { $0.hasPrefix(deletion.kind) }.isEmpty)
                let gone = Set(history.words.keys).subtracting(left)
                #expect(try history.stillWritten(gone).isEmpty)
                #expect(!history.hasFile(deletion.kind))
            }
            if milliseconds == 0 { #expect(wasMidway) }
        }
    }
}
