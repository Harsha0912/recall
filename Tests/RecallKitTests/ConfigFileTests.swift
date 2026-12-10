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
