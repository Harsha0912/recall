import Testing

@testable import RecallScreen

private final class PageNode: AccessibilityNode {
    var role: String?
    var label: String?
    var title: String?
    var document: String?
    var children: [PageNode]
    let subrole: String? = nil
    var value: String?
    var url: String?
    private(set) var reads = 0
    let placeholder: String? = nil

    init(
        _ role: String?,
        label: String? = nil,
        title: String? = nil,
        document: String? = nil,
        _ children: [PageNode] = []
    ) {
        self.role = role
        self.label = label
        self.title = title
        self.document = document
        self.children = children
    }

    var urlRead: AttributeRead { .missing }
    var documentRead: AttributeRead {
        reads += 1
        return document.map(AttributeRead.value) ?? .missing
    }
    var childrenRead: [PageNode]? {
        reads += 1
        return children
    }
}

struct CallPageTests {
    private let room = "https://meet.example/abc"
    private let rules = CallPage<PageNode>.Rules(
        button: "Leave call",
        needsButton: true,
        room: { $0.hasPrefix("https://meet.example/") ? String($0.dropFirst(21)) : nil },
        commonTitles: ["meet"]
    )

    private final class Window {
        let leave = PageNode("AXButton", label: "Leave call")
        let page: PageNode
        let tab: PageNode
        let node: PageNode

        init(_ address: String, title: String = "Weekly call", button: Bool = true) {
            page = PageNode("AXWebArea", title: title, button ? [leave] : [])
            tab = PageNode("AXRadioButton", title: title + " - Audio playing")
            node = PageNode("AXWindow", document: address, [PageNode("AXTabGroup", [tab]), page])
        }

        func show(_ address: String?, title: String) {
            node.document = address
            node.title = title + " - Browser"
            page.title = title
            page.children = []
        }
    }

    private func find(_ windows: [Window], rules: CallPage<PageNode>.Rules? = nil)
        -> CallPage<PageNode>?
    {
        CallPage.find(in: windows.map(\.node), rules: rules ?? self.rules, inTime: { true })
    }

    private func look(_ page: inout CallPage<PageNode>, _ windows: [Window]) -> CallPageState {
        page.look(in: windows.map(\.node), rules: rules, inTime: { true })
    }

    @Test func theCallNeedsItsRoomAndButton() {
        #expect(find([Window("https://other.example/")]) == nil)
        #expect(find([Window(room, button: false)]) == nil)
        let window = Window(room, button: false)
        window.tab.role = "AXButton"
        window.tab.label = "Leave call"
        #expect(find([window]) == nil)
        #expect(find([Window("https://other.example/"), Window(room)])?.room == "abc")
        let optional = CallPage<PageNode>.Rules(
            button: "Leave call",
            needsButton: false,
            room: rules.room
        )
        #expect(find([Window(room, button: false)], rules: optional) != nil)
        #expect(CallPage.find(in: [Window(room).node], rules: rules, inTime: { false }) == nil)
    }

    @Test func onlyAButtonWithTheExactNameCounts() {
        func finds(_ node: PageNode) -> Bool {
            let window = Window(room, button: false)
            window.page.children = [PageNode("AXGroup", [node])]
            return find([window]) != nil
        }
        #expect(finds(PageNode("AXButton", label: "Leave call")))
        #expect(finds(PageNode("AXButton", title: "Leave call")))
        #expect(!finds(PageNode("AXButton", label: "Join now")))
        #expect(!finds(PageNode("AXButton", label: "Leave call early?")))
        #expect(!finds(PageNode("AXButton", title: "Leave call early?")))
        #expect(!finds(PageNode("AXStaticText", label: "Leave call")))
        let text = PageNode("AXStaticText")
        text.value = "Leave call"
        #expect(!finds(text))
    }

    @Test(arguments: [(4995, true), (4996, false)])
    func theSearchStopsAfterFiveThousandElements(before: Int, found: Bool) {
        let window = Window(room)
        window.page.children = (0..<before).map { _ in PageNode("AXGroup") } + [window.leave]
        #expect((find([window]) != nil) == found)
    }

    @Test func runningOutOfTimeBesideAnotherRoomIsNotAnEnd() throws {
        let window = Window(room)
        let found = try #require(find([window]))
        let second = Window("https://meet.example/xyz", title: "Next call", button: false)
        let states = (1..<60).map { allowed in
            var page = found
            var checks = 0
            return page.look(in: [window.node, second.node], rules: rules) {
                checks += 1
                return checks <= allowed
            }
        }
        #expect(states.contains(.unreadable))
        #expect(!states.contains(.gone))
        #expect(states.last == .open)
    }

    @Test func aSearchCutShortDoesNotCountAsAMissingButton() throws {
        let window = Window(room)
        let found = try #require(find([window]))
        window.leave.role = nil
        window.page.children = [PageNode("AXButton", label: "Rejoin")]
        var needed = 0
        var whole = found
        let first = whole.look(in: [window.node], rules: rules) {
            needed += 1
            return true
        }
        #expect(first == .unreadable)
        #expect(look(&whole, [window]) == .gone)
        for allowed in 0..<needed {
            var page = found
            var checks = 0
            let state = page.look(in: [window.node], rules: rules) {
                checks += 1
                return checks <= allowed
            }
            #expect(state == .unreadable)
            #expect(look(&page, [window]) == .unreadable)
        }
    }

    @Test func aBackgroundTabStaysOpenAndAClosedOneIsGone() throws {
        let window = Window(room)
        var page = try #require(find([window]))
        #expect(look(&page, [window]) == .open)
        window.show("https://other.example/", title: "Other")
        #expect(look(&page, [window]) == .open)
        window.tab.title = "Other"
        #expect(look(&page, [window]) == .gone)
        window.tab.title = "Meet - ABC"
        #expect(look(&page, [window]) == .open)
        window.tab.title = "Weekly call notes"
        #expect(look(&page, [window]) == .gone)
    }

    @Test func aTabMovedToAnotherWindowIsStillFound() throws {
        let window = Window(room)
        var page = try #require(find([window]))
        window.node.role = nil
        #expect(look(&page, [Window(room)]) == .open)
        #expect(look(&page, [Window("https://other.example/", title: "Other")]) == .gone)
        #expect(look(&page, []) == .unreadable)
    }

    @Test func anotherRoomIsNotTheSameCall() throws {
        let window = Window(room)
        var page = try #require(find([window]))
        window.show("https://meet.example/xyz", title: "Next call")
        window.tab.title = "Next call"
        #expect(look(&page, [window]) == .gone)
    }

    @Test(arguments: [true, false])
    func aSecondCallInFrontEndsTheAcceptedOne(sameWindow: Bool) throws {
        let window = Window(room)
        var page = try #require(find([window]))
        window.show("https://other.example/", title: "Other")
        let second = sameWindow ? window : Window("https://meet.example/xyz", title: "Next call")
        if sameWindow { window.show("https://meet.example/xyz", title: "Next call") }
        let windows = sameWindow ? [window] : [window, second]
        second.page.children = []
        var lobby = page
        #expect(look(&lobby, windows) == .gone)
        second.page.children = [PageNode("AXButton", label: "Leave call")]
        #expect(look(&page, windows) == .gone)
    }

    @Test func theLeaveButtonDecidesWhenTwoRoomsShow() throws {
        let window = Window(room)
        let page = try #require(find([window]))
        let second = Window("https://meet.example/xyz", title: "Next call", button: false)
        var call = page
        for _ in 0..<3 { #expect(look(&call, [window, second]) == .open) }
        #expect(find([second, window])?.room == "abc")
        second.page.children = [PageNode("AXButton", label: "Leave call")]
        #expect(look(&call, [window, second]) == .gone)
        #expect(find([second, window]) == nil)
        window.page.children = []
        call = page
        #expect(look(&call, [window, second]) == .gone)
        #expect(find([window, second])?.room == "xyz")
        second.page.children = []
        call = page
        #expect(look(&call, [window, second]) == .gone)
        let optional = CallPage<PageNode>.Rules(
            button: "Leave call",
            needsButton: false,
            room: rules.room
        )
        #expect(find([window, second], rules: optional) == nil)
        #expect(find([window], rules: optional)?.room == "abc")
        #expect(find([window, Window(room, button: false)], rules: optional)?.room == "abc")
    }

    private var guarded: CallPage<PageNode>.Rules {
        var rules = self.rules
        rules.mayRead = { $0?.isEmpty == false && $0?.contains("(Private)") == false }
        return rules
    }

    @Test(arguments: ["Weekly call (Private)", "", nil] as [String?])
    func aPrivateOrUnnamedWindowIsSkippedBeforeItsPageIsRead(title: String?) throws {
        let hidden = Window(room)
        hidden.node.title = title
        #expect(find([hidden], rules: guarded) == nil)
        #expect(hidden.node.reads == 0)
        #expect(hidden.page.reads == 0)
        let window = Window("https://meet.example/xyz", title: "Next call")
        window.node.title = "Next call - Browser"
        var page = try #require(find([hidden, window], rules: guarded))
        #expect(page.room == "xyz")
        func look() -> CallPageState {
            page.look(in: [hidden, window].map(\.node), rules: guarded, inTime: { true })
        }
        #expect(look() == .open)
        window.show("https://other.example/", title: "Other")
        window.tab.title = "Other"
        #expect(look() == (title?.isEmpty == false ? .gone : .unreadable))
        #expect(hidden.node.reads == 0)
        #expect(hidden.page.reads == 0)
    }

    @Test func aMeetTabThatPlaysIsStillTheSameCall() throws {
        let window = Window(room)
        window.node.title = "Weekly call - Audio playing - Google Chrome"
        var page = try #require(find([window]))
        #expect(look(&page, [window]) == .open)
        window.show("https://other.example/", title: "Other")
        #expect(look(&page, [window]) == .open)
        window.tab.title = "Weekly call - Microphone recording - Audio playing"
        #expect(look(&page, [window]) == .open)
    }

    @Test func anotherRoomEndsTheCallEvenBesideAnUnreadWindow() throws {
        let window = Window(room)
        var page = try #require(find([window]))
        window.show("https://other.example/", title: "Other")
        let second = Window("https://meet.example/xyz", title: "Next call")
        let unread = Window("https://other.example/", title: "Another")
        unread.show(nil, title: "Another")
        #expect(look(&page, [window, unread]) == .open)
        #expect(look(&page, [window, second, unread]) == .gone)
        window.tab.title = "Other"
        #expect(look(&page, [window, unread]) == .unreadable)
    }

    @Test func runningOutOfTimeNeverKeepsACallBesideAnotherRoom() throws {
        let window = Window(room)
        let found = try #require(find([window]))
        window.show("https://other.example/", title: "Other")
        let second = Window("https://meet.example/xyz", title: "Next call")
        var seen = Set<CallPageState>()
        for allowed in 0..<60 {
            var page = found
            for _ in 0..<2 {
                var checks = 0
                let state = page.look(in: [window.node, second.node], rules: rules) {
                    checks += 1
                    return checks <= allowed
                }
                seen.insert(state)
            }
        }
        #expect(seen == [.unreadable, .gone])
    }

    @Test func aFinishedPageEndsTheCallAfterTwoLooks() throws {
        let window = Window(room)
        var page = try #require(find([window]))
        window.leave.role = nil
        window.page.children = [PageNode("AXButton", label: "Rejoin")]
        #expect(look(&page, [window]) == .unreadable)
        #expect(look(&page, [window]) == .gone)
        window.page.children = [PageNode("AXButton", label: "Leave call")]
        #expect(look(&page, [window]) == .open)
        window.page.children = []
        #expect(look(&page, [window]) == .open)
    }

    @Test func runningOutOfTimeIsNeverAnAnswer() throws {
        let window = Window(room)
        var page = try #require(find([window]))
        #expect(page.look(in: [window.node], rules: rules, inTime: { false }) == .unreadable)
    }

    @Test func theFrontTabsOwnNameIsNotABackgroundCall() throws {
        let window = Window(room)
        var page = try #require(find([window]))
        window.show("https://other.example/", title: "Weekly call")
        #expect(look(&page, [window]) == .gone)
        window.node.children[0].children.append(PageNode("AXRadioButton", title: "Weekly call"))
        #expect(look(&page, [window]) == .open)
    }

    @Test func aCommonTitleNeverStandsForACall() throws {
        let window = Window(room, title: "Meet")
        var page = try #require(find([window]))
        window.show("https://other.example/", title: "Other")
        window.tab.title = "Meet - xyz"
        #expect(look(&page, [window]) == .gone)
        window.tab.title = "Meet - abc"
        #expect(look(&page, [window]) == .open)
    }

    @Test func anUnreadAddressIsNotAnEnd() throws {
        let window = Window(room)
        var page = try #require(find([window]))
        window.show(nil, title: "Other")
        window.tab.title = "Other"
        #expect(look(&page, [window]) == .unreadable)
    }

    @Test func aButtonThatAppearsLaterStillMarksTheEnd() throws {
        let optional = CallPage<PageNode>.Rules(
            button: "Leave call",
            needsButton: false,
            room: rules.room
        )
        let window = Window(room, button: false)
        var page = try #require(find([window], rules: optional))
        #expect(look(&page, [window]) == .open)
        window.page.children = [window.leave]
        for _ in 0..<6 { #expect(look(&page, [window]) == .open) }
        window.leave.role = nil
        window.page.children = []
        #expect(look(&page, [window]) == .unreadable)
        #expect(look(&page, [window]) == .gone)
    }

    @Test func aTitleThatArrivesLaterIsRemembered() throws {
        let window = Window(room, title: "Meet")
        var page = try #require(find([window]))
        window.page.title = "Weekly call"
        #expect(look(&page, [window]) == .open)
        window.show("https://other.example/", title: "Other")
        window.tab.title = "Weekly call"
        #expect(look(&page, [window]) == .open)
    }
}
