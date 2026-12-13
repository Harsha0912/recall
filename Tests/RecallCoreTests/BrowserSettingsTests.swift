import Foundation
import Testing

@testable import RecallCore

@Test func browserOverridesDecodeAndApplyWithoutChangingExclusions() throws {
    let settings = try UserSettings.decode(
        from: Data(
            """
            {"alwaysBrowserBundleIDs":["com.example.electron"],
             "neverBrowserBundleIDs":["com.example.picker"]}
            """.utf8
        )
    )
    let base = RecallConfig(dataDirectory: URL(filePath: "/tmp/recall-browser-settings"))
    let config = try settings.applied(to: base)
    #expect(config.alwaysBrowserBundleIDs == ["com.example.electron"])
    #expect(config.neverBrowserBundleIDs == ["com.example.picker"])
    #expect(config.exclusions == base.exclusions)
    let decoded = try JSONDecoder().decode(UserSettings.self, from: JSONEncoder().encode(settings))
    #expect(decoded == settings)
}

@Test func absentBrowserOverridesKeepDetectionDefaults() throws {
    let settings = try UserSettings.decode(from: Data("{}".utf8))
    #expect(settings.alwaysBrowserBundleIDs.isEmpty)
    #expect(settings.neverBrowserBundleIDs.isEmpty)
}

@Test(arguments: [
    "{\"alwaysBrowserBundleIDs\":true}",
    "{\"neverBrowserBundleIDs\":[1]}",
])
func browserOverridesRejectNonStringLists(json: String) {
    #expect(throws: UserSettingsError.self) {
        try UserSettings.decode(from: Data(json.utf8))
    }
}
