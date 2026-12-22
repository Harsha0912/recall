import Testing

@testable import RecallScreen

struct BrowserPagesTests {
    private func shows(
        _ window: FakeNode,
        limit: Int = 5000,
        inTime: () -> Bool = { true }
    ) -> Bool {
        BrowserPages.shows(button: "Leave call", in: window, limit: limit, inTime: inTime)
    }

    private func page(_ children: [FakeNode]) -> FakeNode {
        FakeNode(
            role: "AXWindow",
            children: [
                FakeNode(role: "AXButton", label: "Leave call"),
                FakeNode(
                    role: "AXWebArea",
                    children: [FakeNode(role: "AXGroup", children: children)]
                ),
            ]
        )
    }

    @Test func onlyAButtonInsideThePageCounts() {
        #expect(shows(page([FakeNode(role: "AXButton", label: "Leave call")])))
        #expect(shows(page([FakeNode(role: "AXButton", title: "Leave call")])))
        #expect(!shows(page([])))
        #expect(!shows(page([FakeNode(role: "AXButton", label: "Join now")])))
        #expect(!shows(page([FakeNode(role: "AXStaticText", value: "Leave call")])))
        #expect(!shows(page([FakeNode(role: "AXButton", label: "Leave call early?")])))
    }

    @Test func theSearchStopsAtItsLimits() {
        let window = page([FakeNode(role: "AXButton", label: "Leave call")])
        #expect(!shows(window, limit: 2))
        #expect(!shows(window, inTime: { false }))
    }

    private func room(_ address: String, button: String? = nil, title: String = "Page")
        -> FakeNode
    {
        FakeNode(
            role: "AXWindow",
            title: title,
            children: [
                FakeNode(
                    role: "AXWebArea",
                    url: "https://\(address).example/",
                    children: button.map { [FakeNode(role: "AXButton", label: $0)] } ?? []
                )
            ]
        )
    }

    private func find(
        _ windows: [FakeNode],
        known: String? = nil,
        needsButton: Bool = false,
        inTime: () -> Bool = { true }
    ) -> OpenPage {
        BrowserPages.find(
            in: windows,
            known: known,
            button: "Leave call",
            needsButton: needsButton,
            inTime: inTime,
            mayRead: { $0?.contains("Private") == false },
            name: {
                guard $0.contains("room") else { return nil }
                return String($0.dropFirst(8).prefix { $0 != "." })
            }
        )
    }

    @Test func eachWindowIsCheckedUntilTimeRunsOut() {
        let windows = [room("news"), room("mail"), room("room1")]
        var checks = 0
        func find(allowing count: Int) -> OpenPage {
            checks = 0
            return self.find(
                windows,
                inTime: {
                    checks += 1
                    return checks <= count
                }
            )
        }
        #expect(find(allowing: 3) == .found("room1"))
        #expect(find(allowing: 2) == .none)
        #expect(self.find([room("news")]) == .none)
        #expect(self.find([]) == .none)
    }

    @Test func aPageWithoutTheWantedButtonIsNotOpen() {
        let live = room("room1", button: "Leave call")
        let lobby = room("room1", button: "Join now")
        #expect(find([live], needsButton: true) == .found("room1"))
        #expect(find([lobby], needsButton: true) == .unclear)
        #expect(find([lobby], known: "room1", needsButton: true) == .found("room1"))
        #expect(find([lobby], known: "room2", needsButton: true) == .unclear)
    }

    @Test func anotherRoomOnlyCountsWhenItIsClearWhichOneIsLive() {
        #expect(find([room("room2")], known: "room1") == .found("room2"))
        #expect(find([room("room1"), room("room1")]) == .found("room1"))
        for known in [nil, "room1", "room2"] {
            #expect(find([room("room1"), room("room2")], known: known) == .unclear)
            #expect(
                find([room("room2"), room("room1", button: "Leave call")], known: known)
                    == .found("room1")
            )
            #expect(
                find(
                    [
                        room("room2", button: "Leave call"),
                        room("room1", button: "Leave call"),
                    ],
                    known: known
                ) == .unclear
            )
        }
    }

    @Test func aPrivateWindowIsSkippedBeforeItsPageIsRead() {
        let window = room("room1", button: "Leave call", title: "Page (Private)")
        #expect(find([window]) == .none)
        #expect(find([window], known: "room2") == .none)
        #expect(find([window], needsButton: true) == .none)
        #expect(window.nodeReads == 0)
        #expect(window.roleReads == 0)
        #expect(window.childrenReads == 0)
        #expect(find([window, room("room2")]) == .found("room2"))
    }
}
