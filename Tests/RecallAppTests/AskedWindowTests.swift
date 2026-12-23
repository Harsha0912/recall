import AppKit
import Testing

@testable import RecallApp

@MainActor
private final class OrderedWindow: NSWindow {
    var shown: () -> Void = {}
    override func makeKeyAndOrderFront(_ sender: Any?) { shown() }
}

@MainActor
struct AskedWindowTests {
    @Test func recallComesForwardBeforeTheWindowSomeoneAskedFor() {
        var steps: [String] = []
        let window = OrderedWindow(
            contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        window.shown = { steps.append("window") }
        AskedWindow.show(window) { steps.append("app") }
        #expect(steps == ["app", "window"])
        #expect(!window.isVisible)
    }

    private func steps(
        from front: NSRunningApplication?,
        active: Bool = true,
        movingTo next: [NSRunningApplication] = [],
        opening window: NSWindow? = nil
    ) -> [String] {
        let switches = NotificationCenter()
        let old = NSObject()
        var steps: [String] = []
        var open = Set([ObjectIdentifier(old)])
        let answer = AskedWindow.asking(
            front: { front },
            switches: switches,
            comeForward: { steps.append("forward") },
            isActive: { active },
            windows: { open },
            giveBack: { steps.append("back to \($0.processIdentifier)") }
        ) {
            steps.append("question")
            for app in next {
                switches.post(
                    name: NSWorkspace.didActivateApplicationNotification,
                    object: nil,
                    userInfo: [NSWorkspace.applicationUserInfoKey: app]
                )
            }
            if let window { open.insert(ObjectIdentifier(window)) }
            return 7
        }
        #expect(answer == 7)
        return steps
    }

    @Test func aQuestionGivesTheKeyboardBackToTheAppBefore() throws {
        let others = NSWorkspace.shared.runningApplications.filter { $0 != .current }
        try #require(others.count > 1)
        let first = others[0]
        let second = others[1]
        let asked = ["forward", "question"]
        #expect(steps(from: first) == asked + ["back to \(first.processIdentifier)"])
        #expect(
            steps(from: first, movingTo: [second, .current])
                == asked + ["back to \(second.processIdentifier)"]
        )
        #expect(steps(from: first, active: false) == asked)
        #expect(steps(from: nil) == asked)
    }

    @Test func aQuestionKeepsTheKeyboardWhenRecallIsInUse() throws {
        let other = try #require(NSWorkspace.shared.runningApplications.first { $0 != .current })
        let window = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let asked = ["forward", "question"]
        #expect(steps(from: .current) == asked)
        #expect(steps(from: .current, movingTo: [other, .current]) == asked)
        #expect(steps(from: other, opening: window) == asked)
    }

    @Test func aLateAnswerComesForwardOnlyWhereItWasAskedFor() throws {
        let others = NSWorkspace.shared.runningApplications.filter { $0 != .current }
        try #require(others.count > 1)
        let first = others[0]
        let second = others[1]
        let old = NSObject()
        let new = NSObject()
        func steps(
            from app: NSRunningApplication?,
            front: NSRunningApplication?,
            opened: Bool = false,
            takesKeyboard: Bool = true
        ) -> [String] {
            var steps: [String] = []
            let before = Set([ObjectIdentifier(old)])
            AskedWindow.answering(
                askedFrom: AskedWindow.Place(app: app, windows: before),
                takesKeyboard: takesKeyboard,
                front: { front },
                comeForward: { steps.append("forward") },
                isActive: { true },
                windows: { opened ? before.union([ObjectIdentifier(new)]) : before },
                giveBack: { steps.append("back to \($0.processIdentifier)") }
            ) { steps.append("answer") }
            return steps
        }
        let back = "back to \(first.processIdentifier)"
        #expect(steps(from: first, front: first) == ["forward", "answer", back])
        #expect(
            steps(from: first, front: second) == ["answer", "back to \(second.processIdentifier)"]
        )
        #expect(steps(from: first, front: first, takesKeyboard: false) == ["answer", back])
        #expect(steps(from: first, front: .current) == ["forward", "answer", back])
        #expect(steps(from: first, front: .current, opened: true) == ["forward", "answer"])
        #expect(steps(from: .current, front: .current) == ["forward", "answer"])
    }

    @Test func aLaterQuestionRemembersTheAppInFrontByThen() throws {
        let others = NSWorkspace.shared.runningApplications.filter { $0 != .current }
        try #require(others.count > 1)
        let first = AskedWindow.Place(app: others[0], windows: [])
        let second = AskedWindow.Place(app: others[1], windows: [])
        #expect(first.updated(to: second).app == others[1])
        #expect(first.updated(to: AskedWindow.Place(app: .current, windows: [])).app == others[0])
        #expect(first.updated(to: AskedWindow.Place(app: nil, windows: [])).app == others[0])
    }

    @Test func thePanelComesForwardOnlyWhenSomeoneAskedForIt() throws {
        let panel = SearchPanelController()
        var asked = 0
        var quiet = 0
        panel.present = { _ in asked += 1 }
        panel.presentQuietly = { _ in quiet += 1 }
        defer { panel.dismiss() }
        panel.show(search: nil, state: MenuState(), asked: false) { _ in false }
        panel.show(search: nil, state: MenuState(), asked: false) { _ in false }
        #expect(asked == 0 && quiet == 2)
        panel.show(search: nil, state: MenuState()) { _ in false }
        #expect(asked == 1 && quiet == 2)
    }
}
