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

    @Test func eachWindowIsCheckedUntilTimeRunsOut() {
        func window(_ address: String) -> FakeNode {
            FakeNode(role: "AXWindow", document: address)
        }
        let windows = ["https://a.example/", "https://b.example/", "https://c.example/"].map(window)
        var checks = 0
        func isOpen(_ wanted: String, allowing count: Int) -> Bool {
            checks = 0
            return BrowserPages.isOpen(
                in: windows,
                button: nil,
                inTime: {
                    checks += 1
                    return checks <= count
                },
                where: { $0 == wanted }
            )
        }
        #expect(isOpen("https://c.example/", allowing: 3))
        #expect(!isOpen("https://c.example/", allowing: 2))
        #expect(!isOpen("https://d.example/", allowing: 9))
        #expect(checks == 3)
    }

    @Test func aPageWithoutTheWantedButtonIsNotOpen() {
        func window(_ label: String) -> FakeNode {
            FakeNode(
                role: "AXWindow",
                document: "https://a.example/",
                children: [
                    FakeNode(
                        role: "AXWebArea",
                        children: [FakeNode(role: "AXButton", label: label)]
                    )
                ]
            )
        }
        func isOpen(_ label: String) -> Bool {
            BrowserPages.isOpen(
                in: [window(label)],
                button: "Leave call",
                inTime: { true },
                where: { _ in true }
            )
        }
        #expect(isOpen("Leave call"))
        #expect(!isOpen("Join now"))
    }
}
