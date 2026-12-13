import Foundation
import RecallCore
import RecallKit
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
                + "context ctrl+opt+cmd+K"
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
