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

@Test func reasonNamesTheRuleThatMatched() {
    #expect(
        list.exclusionReason(bundleID: "com.1password.1password", windowTitle: "", url: nil)
            == .blockedApp(bundleID: "com.1password.1password")
    )
    #expect(
        list.exclusionReason(bundleID: "com.google.Chrome", windowTitle: "Incognito", url: nil)
            == .privateWindow
    )
    #expect(
        list.exclusionReason(
            bundleID: "com.google.Chrome",
            windowTitle: "Accounts",
            url: "https://secure.bank.com/accounts"
        ) == .blockedHost("bank.com")
    )
}

@Test func reasonIsNilForOrdinaryMoment() {
    #expect(
        list.exclusionReason(
            bundleID: "com.apple.Safari",
            windowTitle: "Swift docs",
            url: "https://swift.org"
        ) == nil
    )
}

@Test func blockedAppWinsOverOtherRules() {
    let reason = list.exclusionReason(
        bundleID: "com.1password.1password",
        windowTitle: "Incognito",
        url: "https://bank.com"
    )
    #expect(reason == .blockedApp(bundleID: "com.1password.1password"))
}

@Test func defaultsBlockCommonPasswordManagers() {
    let passwordManagers = [
        "com.bitwarden.desktop",
        "com.apple.Passwords",
        "com.lastpass.LastPass",
        "org.keepassxc.keepassxc",
    ]
    for bundleID in passwordManagers {
        #expect(ExclusionList.defaults.excludesApp(bundleID: bundleID))
    }
}

@Test func defaultsBlockStarterBankAndHealthSites() {
    #expect(ExclusionList.defaults.excludesURL("https://secure.chase.com/web/auth"))
    #expect(ExclusionList.defaults.excludesURL("https://healthy.kp.org/"))
    #expect(!ExclusionList.defaults.excludesURL("https://github.com"))
}

@Test func defaultsDetectPrivateWindowsOfCommonBrowsers() {
    let titles = [
        "Mozilla Firefox Private Browsing",
        "New Tab - Google Chrome (Incognito)",
        "New tab - Profile 1 - Microsoft Edge InPrivate",
    ]
    for title in titles {
        #expect(ExclusionList.defaults.isPrivateWindow(title: title))
    }
}

@Test func userAddedHostIsBlocked() {
    var custom = ExclusionList.defaults
    custom.hosts.append("mycreditunion.org")
    #expect(custom.excludesURL("https://online.mycreditunion.org/login"))
}
