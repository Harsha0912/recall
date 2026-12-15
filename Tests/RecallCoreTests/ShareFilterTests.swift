import Foundation
import Testing

@testable import RecallCore

private let filter = ShareFilter(
    bundleIDs: ["com.example.Vault", "com.google.Chrome"],
    hosts: ["bank.example", "https://Health.example/records"]
)

@Test func anEmptyFilterHidesNothing() {
    let empty = ShareFilter()

    #expect(empty.isEmpty)
    #expect(!empty.hides(bundleID: "com.example.Vault", url: "https://bank.example/"))
}

@Test func aHiddenAppIsMatchedIgnoringCaseWithItsWebApps() {
    #expect(filter.hides(bundleID: "com.example.Vault", url: nil))
    #expect(filter.hides(bundleID: "COM.EXAMPLE.VAULT", url: nil))
    #expect(filter.hides(bundleID: "com.google.Chrome.app.abcdef", url: nil))
    #expect(!filter.hides(bundleID: "com.example.VaultHelper", url: nil))
    #expect(!filter.hides(bundleID: "com.apple.Notes", url: nil))
}

@Test func aHiddenSiteCoversItsSubdomainsAndOnlyThem() {
    let safari = "com.apple.Safari"

    #expect(filter.hides(bundleID: safari, url: "https://bank.example/login"))
    #expect(filter.hides(bundleID: safari, url: "https://www.BANK.example:8443/x?y=1"))
    #expect(filter.hides(bundleID: safari, url: "https://health.example/"))
    #expect(!filter.hides(bundleID: safari, url: "https://notbank.example/"))
    #expect(!filter.hides(bundleID: safari, url: "https://example.com/?next=bank.example"))
    #expect(!filter.hides(bundleID: safari, url: nil))
    #expect(!filter.hides(bundleID: safari, url: "not a url"))
}

@Test func anEmptyEntryHidesNothing() {
    let blank = ShareFilter(bundleIDs: [""], hosts: ["", "  "])

    #expect(!blank.isEmpty)
    #expect(!blank.hides(bundleID: "", url: "https://example.com/"))
    #expect(!blank.hides(bundleID: "com.apple.Notes", url: nil))
}

@Test func settingsFillTheFilterAndLeaveRecordingAlone() throws {
    let settings = try UserSettings.decode(
        from: Data(
            """
            {"claudeHiddenBundleIDs":["com.example.Vault"],
             "claudeHiddenHosts":["bank.example"]}
            """.utf8
        )
    )
    let base = RecallConfig(dataDirectory: URL(filePath: "/tmp/recall-share-filter"))
    let config = try settings.applied(to: base)

    let wanted = ShareFilter(bundleIDs: ["com.example.Vault"], hosts: ["bank.example"])
    #expect(config.claudeHidden == wanted)
    #expect(config.exclusions == base.exclusions)
    #expect(try UserSettings.decode(from: Data("{}".utf8)).applied(to: base).claudeHidden.isEmpty)
}

@Test(arguments: [false, true])
func retiredScreenTextSwitchDoesNotPreventLoadingPrivacyRules(_ value: Bool) throws {
    let data = Data(
        """
        {"claudeScreenText":\(value),"claudeHiddenBundleIDs":["example.notes"],
        "aiHiddenIntervals":[{"bundleID":"example.editor","start":1,"end":5}]}
        """.utf8
    )
    let loaded = try UserSettings.decode(from: data)
    let config = try loaded.applied(
        to: RecallConfig(dataDirectory: URL(filePath: "/tmp/recall-share-filter"))
    )
    #expect(config.claudeHidden.hides(bundleID: "example.notes", url: nil))
    #expect(
        config.claudeHidden.hides(
            bundleID: "example.editor",
            url: nil,
            at: Date(timeIntervalSinceReferenceDate: 3)
        )
    )
    #expect(
        !String(decoding: try JSONEncoder().encode(loaded), as: UTF8.self).contains(
            "claudeScreenText"
        )
    )
}
