import AppKit
import Foundation
import RecallKit
import RecallTestSupport
import SwiftUI
import Testing

@testable import RecallApp

@MainActor
@Test(
    .enabled(if: ProcessInfo.processInfo.environment["RECALL_UPDATE_PICTURE"] != nil),
    .timeLimit(.minutes(1))
)
func updateSettingsDrawOffscreenForGeneratedStates() async throws {
    let folder = URL(
        fileURLWithPath: try #require(ProcessInfo.processInfo.environment["RECALL_UPDATE_PICTURE"])
    )
    let feed = try #require(URL(string: "https://updates.example.com/appcast.xml"))
    let now = Date()
    func ready(_ change: (inout AppUpdateMenuState) -> Void = { _ in }) -> AppUpdateMenuState {
        var update = AppUpdateMenuState(
            availability: .ready(feed: feed),
            consent: .off,
            canCheck: true
        )
        change(&update)
        return update
    }
    let states: [(String, AppUpdateMenuState)] = [
        ("1-ready", ready()),
        ("2-downloading", ready { $0.nowStep = .downloading("1.0.1") }),
        (
            "3-waiting-for-call",
            ready {
                $0.pendingVersion = "1.0.1"
                $0.waiting = .inCall
                $0.nowStep = .waiting("1.0.1")
            }
        ),
        (
            "4-restarting",
            ready {
                $0.pendingVersion = "1.0.1"
                $0.nowStep = .restarting("1.0.1")
            }
        ),
        (
            "5-canceled",
            ready {
                $0.pendingVersion = "1.0.1"
                $0.waiting = .restartChoice
                $0.nowResult = .canceled(installsOnQuit: "1.0.1")
                $0.nowResultAt = now
            }
        ),
        (
            "6-low-space",
            ready {
                $0.nowResult = .lowSpace("1.0.1", 616_000_000)
                $0.nowResultAt = now
            }
        ),
        (
            "7-not-signed",
            ready {
                $0.mayUpdateNow = false
            }
        ),
        (
            "9-not-restarted",
            ready {
                $0.pendingVersion = "1.0.1"
                $0.waiting = .restartChoice
                $0.nowResult = .notRestarted("1.0.1", canRetry: true)
                $0.nowResultAt = now
            }
        ),
        (
            "10-space-unknown",
            ready {
                $0.nowResult = .spaceUnknown("1.0.1")
                $0.nowResultAt = now
            }
        ),
        (
            "11-library-unready",
            ready {
                $0.nowResult = .libraryUnready
                $0.nowResultAt = now
            }
        ),
        (
            "12-failed-startup",
            ready {
                $0.pendingVersion = "1.0.1"
                $0.waiting = .startupFailed
            }
        ),
        (
            "13-failed-startup-after-request",
            ready {
                $0.pendingVersion = "1.0.1"
                $0.waiting = .startupFailed
                $0.nowResult = .libraryFailed(installsOnQuit: "1.0.1")
                $0.nowResultAt = now
            }
        ),
        (
            "14-handed-off",
            ready {
                $0.pendingVersion = "1.0.1"
                $0.nowStep = .handedOff("1.0.1")
            }
        ),
        (
            "15-library-lost-while-waiting-for-call",
            ready {
                $0.pendingVersion = "1.0.1"
                $0.waiting = .restartChoice
                $0.nowResult = .libraryFailed(installsOnQuit: "1.0.1")
                $0.nowResultAt = now
            }
        ),
        (
            "16-canceled-then-check-for-updates",
            ready {
                $0.pendingVersion = "1.0.1"
                $0.waiting = .restartChoice
                $0.consent = .notify
                $0.nowResult = .canceled(installsOnQuit: "1.0.1")
                $0.nowResultAt = now.addingTimeInterval(-1)
            }
        ),
        (
            "8-rc4-preview",
            AppUpdateMenuState(
                availability: .unavailable(.notConfigured),
                consent: .undecided,
                canCheck: false
            )
        ),
    ]
    let libraryLost: Set = [
        "12-failed-startup", "13-failed-startup-after-request",
        "15-library-lost-while-waiting-for-call",
    ]
    for (name, update) in states {
        var state = MenuState()
        state.isDatabaseOpen = true
        state.lastTick = .recording
        if libraryLost.contains(name) { state.markDatabaseLost() }
        state.appUpdate = update
        let model = SettingsModel(
            login: LoginItem(service: FakeLoginItemService(afterRegister: .enabled)),
            dataDirectory: folder.appendingPathComponent("data-\(name)"),
            usage: { nil },
            handle: { _ in }
        )
        model.present(.general, state: state)
        let size = NSSize(width: 820, height: 600)
        let host = NSHostingView(
            rootView: SettingsView(model: model)
                .frame(width: size.width, height: size.height)
                .background(Color(nsColor: .windowBackgroundColor))
        )
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: folder.appendingPathComponent("settings-\(name).png"))

        let menu = MenuModel.entries(for: state, now: now).compactMap { entry -> String? in
            switch entry {
            case .info(let line): "info    \(line)"
            case .button(let button):
                "button  \(button.title)\(button.isEnabled ? "" : " (disabled)")"
            case .separator, .submenu, .header: nil
            }
        }
        let label = "menu bar label: \(update.activityLabel ?? "none")"
        try (menu + [label]).joined(separator: "\n").write(
            to: folder.appendingPathComponent("menu-\(name).txt"),
            atomically: true,
            encoding: .utf8
        )
        #expect(!model.entries.isEmpty)
    }
}
