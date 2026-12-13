import Foundation
import Testing

@testable import RecallCore

@Test func theDigestIsOffAtThreeByDefault() {
    let config = RecallConfig()

    #expect(config.digest.isEnabled == false)
    #expect(config.digest.resolvedHour == 3)
}

@Test func configJSONTurnsTheDigestOnAtAnHour() throws {
    let json = #"{"digest": {"enabled": true, "hour": 22}}"#

    let config = try UserSettings.decode(from: Data(json.utf8)).applied(to: RecallConfig())

    #expect(config.digest.isEnabled)
    #expect(config.digest.resolvedHour == 22)
}

@Test(arguments: [
    (#"{"digest": {"on": true}}"#, "Unknown keys: digest.on"),
    (#"{"digest": {"hour": 24}}"#, "digest.hour is 24"),
    (#"{"digest": {"hour": -1}}"#, "digest.hour is -1"),
    (#"{"digest": {"enabled": "yes"}}"#, "digest an object"),
])
func badDigestSettingsAreClearErrors(json: String, expectedText: String) {
    do {
        _ = try UserSettings.decode(from: Data(json.utf8)).applied(to: RecallConfig())
        Issue.record("expected an error for \(json)")
    } catch let error as UserSettingsError {
        #expect(error.description.contains(expectedText), "\(error.description)")
    } catch {
        Issue.record("unexpected \(error)")
    }
}

@Test func aPlainTextFolderIsOffByDefaultAndMustBeAFullPath() throws {
    let home = URL(fileURLWithPath: "/Volumes/Example")
    #expect(RecallConfig().digest.plainTextFolderURL(home: home) == nil)
    #expect(
        DigestSettings(plainTextFolder: "~/Digests").plainTextFolderURL(home: home)?.path
            == "/Volumes/Example/Digests"
    )
    #expect(
        DigestSettings(plainTextFolder: "/tmp/d").plainTextFolderURL(home: home)?.path == "/tmp/d"
    )
    #expect(DigestSettings(plainTextFolder: "Digests").plainTextFolderURL(home: home) == nil)

    let json = #"{"digest": {"plainTextFolder": "Digests"}}"#
    #expect(
        throws: UserSettingsError.notAnAbsolutePath(key: "digest.plainTextFolder", value: "Digests")
    ) {
        try UserSettings.decode(from: Data(json.utf8)).applied(to: RecallConfig())
    }
}
