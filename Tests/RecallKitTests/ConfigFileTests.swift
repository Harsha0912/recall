import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

private func folder(withConfig json: String?) throws -> URL {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-config-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    if let json {
        try Data(json.utf8).write(to: ConfigFile.url(in: folder))
    }
    return folder
}

@Test func noConfigFileMeansDefaults() throws {
    let directory = try folder(withConfig: nil)
    #expect(try ConfigFile.load(dataDirectory: directory) == RecallConfig(dataDirectory: directory))
}

@Test func configLinkToMissingFileIsAnError() throws {
    let directory = try folder(withConfig: nil)
    try FileManager.default.createSymbolicLink(
        atPath: ConfigFile.url(in: directory).path,
        withDestinationPath: directory.appendingPathComponent("missing/config.json").path
    )
    #expect(throws: ConfigFileError.self) {
        _ = try ConfigFile.load(dataDirectory: directory)
    }
}

@Test func configLinkToMissingFileStillCountsAsAFile() throws {
    let directory = try folder(withConfig: nil)
    #expect(!ConfigFile.exists(in: directory))
    try FileManager.default.createSymbolicLink(
        atPath: ConfigFile.url(in: directory).path,
        withDestinationPath: directory.appendingPathComponent("missing/config.json").path
    )
    #expect(ConfigFile.exists(in: directory))
}

@Test func configFileAddsAppsAndHostsOnTopOfTheDefaults() throws {
    let directory = try folder(
        withConfig: """
            {"excludedBundleIDs": ["com.example.BankApp"],
             "excludedHosts": ["mycreditunion.org"],
             "captureIntervalSeconds": 5}
            """
    )

    let config = try ConfigFile.load(dataDirectory: directory)

    #expect(config.captureInterval == 5)
    #expect(config.exclusions.bundleIDs.isSuperset(of: ExclusionList.defaults.bundleIDs))
    #expect(config.exclusions.hosts.contains("chase.com"))
    let reason = config.exclusions.exclusionReason(
        bundleID: "com.apple.Safari",
        windowTitle: "Login",
        url: "https://online.mycreditunion.org/"
    )
    #expect(reason == .blockedHost("mycreditunion.org"))
    let app = config.exclusions.exclusionReason(
        bundleID: "com.example.bankapp",
        windowTitle: "",
        url: nil
    )
    #expect(app == .blockedApp(bundleID: "com.example.bankapp"))
}

@Test(arguments: [
    ("{not json", "not valid JSON"),
    ("[\"bank.com\"]", "JSON object"),
    ("{\"excludedHost\": [\"bank.com\"]}", "Unknown keys: excludedHost"),
    ("{\"excludedHosts\": \"bank.com\"}", "lists of strings"),
    ("{\"captureIntervalSeconds\": 0.1}", "at least 0.5"),
])
func brokenConfigFileIsAClearError(json: String, expectedText: String) throws {
    let directory = try folder(withConfig: json)
    do {
        _ = try ConfigFile.load(dataDirectory: directory)
        Issue.record("expected an error for \(json)")
    } catch let error as ConfigFileError {
        #expect(error.description.contains(expectedText))
        #expect(error.description.contains("config.json"))
    }
}

@Test func configShowCoversEveryArea() throws {
    var config = RecallConfig()
    config.server = ServerSettings(enabled: true, port: 4040)
    config.audio = AudioSettings(multilingual: true)
    config.hotKeys = HotKeySettings(callMode: "")

    let lines = ConfigSummary.lines(config: config, hardware: .light)

    #expect(
        lines.contains {
            $0.hasPrefix("Transcription: Parakeet v3") && $0.hasSuffix("no (live names only)")
        }
    )
    #expect(lines.contains("Server:        on at 127.0.0.1:4040, browser origins allowed: none"))
    #expect(
        lines.contains(
            "Hot keys:      pause ctrl+opt+cmd+R, call mode off, search ctrl+opt+cmd+F, "
                + "context ctrl+opt+cmd+K, pin ctrl+opt+cmd+P"
        )
    )
    #expect(lines.contains { $0.hasPrefix("Visual record: on, scale 0.5") })
    #expect(
        lines.contains(
            "Storage:       budget 20.0 GB, lower when the disk is short of space; when full, "
                + "the oldest video goes first, then the oldest audio, and text is kept"
        )
    )
}

@Test func theSummaryListsWhatIsHiddenFromClaude() {
    var config = RecallConfig()
    let empty = ConfigSummary.lines(config: config, hardware: .light)
    #expect(empty.contains("Hidden from Claude, apps:  none"))
    #expect(empty.contains("Hidden from Claude, sites: none"))
    config.claudeHidden = ShareFilter(
        bundleIDs: ["com.apple.Notes", "com.tinyspeck.slackmacgap"],
        hosts: ["bank.example"]
    )

    let lines = ConfigSummary.lines(config: config, hardware: .light)

    #expect(
        lines.contains("Hidden from Claude, apps:  com.apple.Notes, com.tinyspeck.slackmacgap")
    )
    #expect(lines.contains("Hidden from Claude, sites: bank.example"))
}

@Test func hidingAnAppFromClaudeKeepsTheRestOfTheConfigFile() throws {
    let directory = try folder(
        withConfig: """
            {"claudeHiddenBundleIDs": ["com.apple.Notes"], "excludedHosts": ["mycreditunion.org"]}
            """
    )
    defer { try? FileManager.default.removeItem(at: directory) }

    #expect(try ConfigFile.hideAppFromClaude("com.tinyspeck.slackmacgap", dataDirectory: directory))
    #expect(try !ConfigFile.hideAppFromClaude("COM.apple.notes", dataDirectory: directory))

    let config = try ConfigFile.load(dataDirectory: directory)
    #expect(config.claudeHidden.bundleIDs == ["com.apple.Notes", "com.tinyspeck.slackmacgap"])
    #expect(config.exclusions.hosts.contains("mycreditunion.org"))
}

@Test func hidingAnAppFromClaudeWritesAConfigFileWhenThereIsNone() throws {
    let directory = try folder(withConfig: nil)
    defer { try? FileManager.default.removeItem(at: directory) }

    try ConfigFile.hideAppFromClaude("com.apple.Notes", dataDirectory: directory)

    let hidden = try ConfigFile.load(dataDirectory: directory).claudeHidden
    #expect(hidden.bundleIDs == ["com.apple.Notes"])
}

@Test func theServerSwitchKeepsTheRestOfTheConfigFile() throws {
    let directory = try folder(
        withConfig: """
            {"excludedHosts": ["mycreditunion.org"], "server": {"port": 4000}}
            """
    )
    defer { try? FileManager.default.removeItem(at: directory) }

    try ConfigFile.setServerEnabled(true, dataDirectory: directory)
    let on = try ConfigFile.load(dataDirectory: directory)
    #expect(on.server == ServerSettings(enabled: true, port: 4000))
    #expect(on.exclusions.hosts.contains("mycreditunion.org"))

    try ConfigFile.setServerEnabled(false, dataDirectory: directory)
    #expect(try ConfigFile.load(dataDirectory: directory).server.isEnabled == false)
}

@Test func theServerSwitchWritesAConfigFileWhenThereIsNone() throws {
    let directory = try folder(withConfig: nil)
    defer { try? FileManager.default.removeItem(at: directory) }

    try ConfigFile.setServerEnabled(true, dataDirectory: directory)

    #expect(try ConfigFile.load(dataDirectory: directory).server.isEnabled)
}

@Test func theServerSwitchLeavesABrokenConfigFileAlone() throws {
    let directory = try folder(withConfig: "{not json")
    defer { try? FileManager.default.removeItem(at: directory) }

    #expect(throws: ConfigFileError.self) {
        try ConfigFile.setServerEnabled(true, dataDirectory: directory)
    }
    let text = try String(contentsOf: ConfigFile.url(in: directory), encoding: .utf8)
    #expect(text == "{not json")
}

@Test func browserAudioRequiresExplicitPrivateWindowsAndAllowsReverting() throws {
    let directory = try folder(withConfig: nil)
    defer { try? FileManager.default.removeItem(at: directory) }
    let defaults = try ConfigFile.BrowserAudio(dataDirectory: directory)
    #expect(!defaults.enabled && !defaults.privateWindows)
    #expect(throws: ConfigFile.BrowserAudio.Failure.requiresPrivateWindows) {
        try defaults.save(true)
    }
    #expect(!ConfigFile.exists(in: directory))
    let file = ConfigFile.url(in: directory)
    try Data(#"{"recordUnverifiedBrowserAudio":true,"recordPrivateWindows":false}"#.utf8).write(
        to: file
    )
    let saved = try ConfigFile.BrowserAudio(dataDirectory: directory)
    #expect(saved.enabled && !saved.privateWindows)
    try saved.save(false)
    let exclusions = try ConfigFile.load(dataDirectory: directory).exclusions
    #expect(!exclusions.recordsUnverifiedBrowserAudio && !exclusions.recordsPrivateWindows)
}

@Test func browserAudioChangesOnlyTheSavedOptIn() throws {
    let directory = try folder(
        withConfig: """
            {"recordPrivateWindows":true,"excludedHosts":["bank.example"],
             "excludedBundleIDs":["example.excluded"],"server":{"port":4040},
             "audio":{"retentionDays":15},"captureIntervalSeconds":2}
            """
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let control = RecordingControl(dataDirectory: directory)
    try control.write(RecordingState(paused: true, callMode: false))
    let before = try Data(contentsOf: control.fileURL)
    let initial = try ConfigFile.load(dataDirectory: directory)
    for value in [true, false] {
        let saved = try ConfigFile.BrowserAudio(dataDirectory: directory)
        #expect(saved.enabled != value && saved.privateWindows)
        try saved.save(value)
        var expected = initial
        expected.exclusions.recordsUnverifiedBrowserAudio = value
        #expect(try ConfigFile.load(dataDirectory: directory) == expected)
        #expect(try Data(contentsOf: control.fileURL) == before)
    }
}

@Test func browserAudioRefusesStaleOrCorruptSettings() throws {
    let directory = try folder(withConfig: #"{"recordPrivateWindows":true}"#)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = ConfigFile.url(in: directory)
    let saved = try ConfigFile.BrowserAudio(dataDirectory: directory)
    try ConfigFile.setServerEnabled(true, dataDirectory: directory)
    #expect(throws: ConfigFile.BrowserAudio.Failure.changed) { try saved.save(true) }
    #expect(try ConfigFile.load(dataDirectory: directory).server.isEnabled)
    for invalid in ["{", #"{"captureIntervalSeconds":0}"#, #"{"recordPrivateWindows":"yes"}"#] {
        let bytes = Data(invalid.utf8)
        try bytes.write(to: file)
        #expect(throws: UserSettingsError.self) {
            try ConfigFile.BrowserAudio(dataDirectory: directory)
        }
        #expect(throws: ConfigFile.BrowserAudio.Failure.changed) { try saved.save(true) }
        #expect(try Data(contentsOf: file) == bytes)
    }
    try FileManager.default.removeItem(at: file)
    #expect(throws: ConfigFile.BrowserAudio.Failure.changed) { try saved.save(true) }
    #expect(!ConfigFile.exists(in: directory))
}

@Test func browserAudioRefusesLinksAndConcurrentWrites() throws {
    let directory = try folder(withConfig: #"{"recordPrivateWindows":true}"#)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = ConfigFile.url(in: directory)
    let contents = try Data(contentsOf: file)
    let saved = try ConfigFile.BrowserAudio(dataDirectory: directory)
    try ProcessLock.withConfigurationLock(in: directory) {
        #expect(throws: StorageError.self) { try saved.save(true) }
        #expect(throws: StorageError.self) {
            try ConfigFile.setServerEnabled(true, dataDirectory: directory)
        }
    }
    #expect(try Data(contentsOf: file) == contents)
    let target = directory.appendingPathComponent("original")
    try FileManager.default.moveItem(at: file, to: target)
    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
    #expect(throws: ConfigFile.BrowserAudio.Failure.unsafeFile) { try saved.save(true) }
    #expect(try Data(contentsOf: target) == contents)
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: file.path) == target.path)
}

@Test func browserAudioRejectsRedirectedAndNonregularConfigLocks() throws {
    let directory = try folder(withConfig: #"{"recordPrivateWindows":true}"#)
    defer { try? FileManager.default.removeItem(at: directory) }
    let outside = try folder(withConfig: nil)
    defer { try? FileManager.default.removeItem(at: outside) }
    let file = ConfigFile.url(in: directory)
    let initial = try Data(contentsOf: file)
    let saved = try ConfigFile.BrowserAudio(dataDirectory: directory)
    let lock = directory.appendingPathComponent("config.json.lock", isDirectory: false)
    let target = outside.appendingPathComponent("sentinel")
    let files = FileManager.default

    func refused() throws {
        #expect(throws: StorageError.self) { try saved.save(true) }
        #expect(throws: StorageError.self) {
            try ConfigFile.setServerEnabled(true, dataDirectory: directory)
        }
        #expect(try Data(contentsOf: file) == initial)
    }

    try files.createSymbolicLink(at: lock, withDestinationURL: target)
    try refused()
    #expect(!files.fileExists(atPath: target.path))
    let sentinel = Data("unchanged".utf8)
    try sentinel.write(to: target)
    try refused()
    try files.removeItem(at: lock)
    try files.linkItem(at: target, to: lock)
    try refused()
    #expect(try Data(contentsOf: target) == sentinel)
    try files.removeItem(at: lock)
    try files.createDirectory(at: lock, withIntermediateDirectories: false)
    try refused()
}
