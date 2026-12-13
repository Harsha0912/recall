import Foundation
import Testing

@testable import RecallCore

@Test func privateWindowsAreLeftOutUnlessTheSettingSaysOtherwise() throws {
    #expect(!ExclusionList.defaults.recordsPrivateWindows)
    #expect(ExclusionList.defaults.isPrivateWindow(title: "New Incognito Tab"))
    #expect(ExclusionList.defaults.privateWindowsLine == "Private windows: left out")

    let settings = try UserSettings.decode(from: Data(#"{"recordPrivateWindows": true}"#.utf8))
    let config = try settings.applied(to: RecallConfig())

    #expect(config.exclusions.recordsPrivateWindows)
    #expect(!config.exclusions.isPrivateWindow(title: "New Incognito Tab"))
    #expect(config.exclusions.privateWindowsLine == "Private windows: recorded")
    #expect(config.exclusions.hosts == ExclusionList.defaults.hosts)
    #expect(config.exclusions.bundleIDs == ExclusionList.defaults.bundleIDs)
}

@Test func aConfigWithoutTheKeyOrWithFalseChangesNothing() throws {
    for text in ["{}", #"{"recordPrivateWindows": false}"#] {
        let settings = try UserSettings.decode(from: Data(text.utf8))
        #expect(try settings.applied(to: RecallConfig()).exclusions == ExclusionList.defaults)
    }
}

@Test func anExclusionListSavedBeforeTheSettingExistedStillReads() throws {
    let old = Data(
        #"{"bundleIDs": ["a.b"], "hosts": ["x.org"], "privateWindowMarkers": ["P"]}"#.utf8
    )
    let list = try JSONDecoder().decode(ExclusionList.self, from: old)

    #expect(!list.recordsPrivateWindows)
    #expect(!list.recordsUnverifiedBrowserAudio)
    #expect(list.isPrivateWindow(title: "P"))
}
