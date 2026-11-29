import Testing

@testable import RecallCore

private let list = ExclusionList(
    bundleIDs: ["com.1password.1password"],
    hosts: ["bank.com"],
    privateWindowMarkers: ["Private Browsing", "Incognito"]
)

@Test func excludesListedApp() {
    #expect(list.excludesApp(bundleID: "com.1password.1password"))
    #expect(!list.excludesApp(bundleID: "com.apple.Safari"))
}

@Test func excludesHostAndItsSubdomains() {
    #expect(list.excludesURL("https://bank.com/login"))
    #expect(list.excludesURL("https://www.bank.com/accounts"))
    #expect(list.excludesURL("https://WWW.BANK.COM"))
}

@Test func doesNotExcludeLookAlikeHosts() {
    #expect(!list.excludesURL("https://notbank.com"))
    #expect(!list.excludesURL("https://bank.com.example.org"))
}

@Test func missingOrBrokenURLIsNotExcluded() {
    #expect(!list.excludesURL(nil))
    #expect(!list.excludesURL("not a url"))
}

@Test func detectsPrivateWindowIgnoringCase() {
    #expect(list.isPrivateWindow(title: "New Tab - Mozilla Firefox private browsing"))
    #expect(list.isPrivateWindow(title: "Google - Incognito"))
    #expect(!list.isPrivateWindow(title: "Inbox - Mail"))
}

@Test func shouldExcludeWhenAnyRuleMatches() {
    #expect(list.shouldExclude(bundleID: "com.1password.1password", windowTitle: "", url: nil))
    #expect(list.shouldExclude(bundleID: "com.apple.Safari", windowTitle: "Incognito", url: nil))
    #expect(
        list.shouldExclude(
            bundleID: "com.apple.Safari",
            windowTitle: "Home",
            url: "https://bank.com"
        )
    )
}

@Test func keepsOrdinaryMoment() {
    #expect(
        !list.shouldExclude(
            bundleID: "com.apple.Safari",
            windowTitle: "Swift docs",
            url: "https://swift.org"
        )
    )
}

@Test func defaultsBlockPasswordManagers() {
    #expect(ExclusionList.defaults.excludesApp(bundleID: "com.1password.1password"))
    #expect(ExclusionList.defaults.excludesApp(bundleID: "com.apple.keychainaccess"))
}
