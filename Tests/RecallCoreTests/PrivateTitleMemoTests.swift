import Testing

@testable import RecallCore

@Test func theMemoRemembersAnswersAndForgetsThemWhenTheMarkersChange() {
    let memo = PrivateTitleMemo()
    var computed = 0
    let ask = { (markers: [String], answer: Bool) in
        memo.answer(title: "Inbox", markers: markers) {
            computed += 1
            return answer
        }
    }

    #expect(ask(["Incognito"], false) == false)
    #expect(ask(["Incognito"], true) == false)
    #expect(computed == 1)
    #expect(ask(["Inbox"], true) == true)
    #expect(computed == 2)
}

@Test func privateWindowAnswersMatchTheMarkersWithTheMemo() {
    let exclusions = ExclusionList.defaults
    for _ in 0..<2 {
        #expect(exclusions.isPrivateWindow(title: "New Incognito Tab"))
        #expect(exclusions.isPrivateWindow(title: "news - private browsing"))
        #expect(!exclusions.isPrivateWindow(title: "Inbox"))
    }
    var custom = ExclusionList.defaults
    custom.privateWindowMarkers = ["Inbox"]
    #expect(custom.isPrivateWindow(title: "Inbox"))
    #expect(!custom.isPrivateWindow(title: "New Incognito Tab"))
}
