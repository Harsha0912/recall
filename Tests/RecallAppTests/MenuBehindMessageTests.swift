import AppKit
import RecallCore
import Testing

@testable import RecallApp

@MainActor
private final class Chosen {
    var actions: [MenuAction] = []
    var messageIsOpen = false
    var messageShown = 0
}

@MainActor
private func items(in menu: NSMenu) -> [NSMenuItem] {
    var all: [NSMenuItem] = []
    for item in menu.items {
        all.append(item)
        if let submenu = item.submenu { all += items(in: submenu) }
    }
    return all
}

@MainActor
private func recording(paused: Bool = false) -> MenuState {
    var state = MenuState()
    state.isDatabaseOpen = true
    state.lastTick = .recording
    state.control.paused = paused
    state.frontApp = FrontApp(name: "Notes", bundleID: "test.notes")
    return state
}

@MainActor
struct MenuBehindMessageTests {
    private func filled(_ chosen: Chosen, paused: Bool = false) -> (StatusMenuRenderer, NSMenu) {
        let renderer = StatusMenuRenderer(
            onAction: { chosen.actions.append($0) },
            isMessageOpen: { chosen.messageIsOpen },
            showMessage: { chosen.messageShown += 1 }
        )
        let menu = NSMenu()
        renderer.populate(menu, state: recording(paused: paused))
        return (renderer, menu)
    }

    private func enabled(_ menu: NSMenu) -> [MenuAction] {
        items(in: menu).filter(\.isEnabled).compactMap { $0.representedObject as? MenuAction }
    }

    private func press(_ item: NSMenuItem) {
        guard let target = item.target as? NSObject, let action = item.action else { return }
        target.perform(action, with: item)
    }

    @Test func onlyPauseChoicesStayAvailableBehindAMessage() {
        let chosen = Chosen()
        chosen.messageIsOpen = true
        let (_, recordingMenu) = filled(chosen)
        #expect(
            enabled(recordingMenu) == [
                .control(.pause), .control(.pauseFor(minutes: 15)),
                .control(.pauseFor(minutes: 60)),
            ]
        )
        let parents = recordingMenu.items.filter { $0.submenu != nil && $0.isEnabled }
        #expect(parents.map(\.title) == ["Pause For"])
        #expect(recordingMenu.items[1].title == StatusMenuRenderer.closeMessageFirst)
        #expect(!recordingMenu.items[1].isEnabled)

        let (_, pausedMenu) = filled(chosen, paused: true)
        #expect(enabled(pausedMenu) == [.control(.resume)])
    }

    @Test func nothingChangesWithoutAMessage() {
        let chosen = Chosen()
        let (_, menu) = filled(chosen)
        #expect(enabled(menu).contains(.openSettings) && enabled(menu).contains(.quit))
        #expect(!menu.items.contains { $0.title == StatusMenuRenderer.closeMessageFirst })
    }

    @Test func aMenuOpenedBeforeTheMessageStillPausesAndShowsTheMessageForTheRest() {
        let chosen = Chosen()
        let (renderer, menu) = filled(chosen)
        chosen.messageIsOpen = true
        let choices = items(in: menu).filter { $0.isEnabled && $0.submenu == nil }
        withExtendedLifetime(renderer) { choices.forEach(press) }
        #expect(chosen.messageShown == choices.count - 3)
        #expect(chosen.messageShown > 0)
        #expect(
            chosen.actions == [
                .control(.pause), .control(.pauseFor(minutes: 15)),
                .control(.pauseFor(minutes: 60)),
            ]
        )
    }

    @Test func macOSDeliversPauseWhileARealMessageIsOpen() throws {
        let app = NSApplication.shared
        let message = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 40, height: 40),
            styleMask: [.borderless],
            backing: .buffered,
            defer: true
        )
        message.isReleasedWhenClosed = false
        let session = app.beginModalSession(for: message)
        defer {
            app.endModalSession(session)
            message.close()
        }
        #expect(app.modalWindow === message)

        let chosen = Chosen()
        let renderer = StatusMenuRenderer { chosen.actions.append($0) }
        defer { withExtendedLifetime(renderer) {} }
        for paused in [false, true] {
            let menu = NSMenu()
            renderer.populate(menu, state: recording(paused: paused))
            for item in items(in: menu) where item.submenu == nil && !item.isSeparatorItem {
                guard item.isEnabled, let action = item.action else { continue }
                #expect(app.sendAction(action, to: item.target, from: item))
            }
        }
        #expect(
            chosen.actions == [
                .control(.pause), .control(.pauseFor(minutes: 15)),
                .control(.pauseFor(minutes: 60)), .control(.resume),
            ]
        )
    }
}
