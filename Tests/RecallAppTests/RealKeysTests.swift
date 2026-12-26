import AppKit
import ApplicationServices
import Foundation
import RecallCore
import RecallKit
import SwiftUI
import Testing

@testable import RecallApp

private final class PlainWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
private func pump(_ seconds: Double) async throws {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        while let event = NSApplication.shared.nextEvent(
            matching: .any,
            until: nil,
            inMode: .default,
            dequeue: true
        ) {
            NSApplication.shared.sendEvent(event)
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor
private func press(_ code: CGKeyCode) async throws {
    for isDown in [true, false] {
        let event = try #require(
            CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: isDown)
        )
        event.post(tap: .cghidEventTap)
        try await pump(0.08)
    }
    try await pump(0.6)
}

@MainActor
private func click(_ place: CGPoint) async throws {
    for kind in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        let event = try #require(
            CGEvent(
                mouseEventSource: nil,
                mouseType: kind,
                mouseCursorPosition: place,
                mouseButton: .left
            )
        )
        event.post(tap: .cghidEventTap)
        try await pump(0.15)
    }
    try await pump(0.6)
}

@MainActor
private func photograph(_ place: CGRect, to file: URL) throws {
    let camera = Process()
    camera.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    camera.arguments = [
        "-x",
        "-R\(Int(place.minX)),\(Int(place.minY)),\(Int(place.width)),\(Int(place.height))",
        file.path,
    ]
    try camera.run()
    camera.waitUntilExit()
    #expect(camera.terminationStatus == 0)
}

@MainActor
@Test(
    .enabled(
        if: ProcessInfo.processInfo.environment["RECALL_THEME_KEYS"] != nil
            && ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true"
    ),
    .timeLimit(.minutes(15))
)
func aRealTabKeyReachesPlaySound() async throws {
    let folder = URL(
        fileURLWithPath: try #require(ProcessInfo.processInfo.environment["RECALL_THEME_KEYS"])
    )
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var notes: [String] = []
    func note(_ line: String) throws {
        notes.append(line)
        try notes.joined(separator: "\n").write(
            to: folder.appendingPathComponent("notes.txt"),
            atomically: true,
            encoding: .utf8
        )
    }
    try note("Started")
    KeptMainLoop.keep()
    for _ in 0..<2_000 where !KeptMainLoop.isKept {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(KeptMainLoop.isKept)
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.finishLaunching()
    try note("Keyboard navigation: \(app.isFullKeyboardAccessEnabled)")
    try note("May press keys: \(AXIsProcessTrusted())")
    let screen = try #require(NSScreen.screens.first)
    let place = CGRect(x: 200, y: 120, width: 720, height: 490)
    for (name, appearance) in looks {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let tape = try fixture.recording(0, seconds: 4)
        let item = try fixture.speech(
            0,
            length: 4,
            segment: tape,
            text: "Synthetic speech about a room."
        )
        let panel = SearchPanelModel()
        panel.update(
            audioState("Audio: mic recording, system recording, 0 clips saved"),
            search: nil
        )
        let script = TickScript()
        panel.showTimeline([item], player: script.player(SilentSounds()))
        let player = try #require(panel.timeline?.player)
        defer { player.stop() }
        let timeline = MomentTimeline(
            items: [item],
            context: fixture.context,
            canAccess: { true },
            onBack: {},
            player: player
        )
        let host = NSHostingView(
            rootView: dressed(timeline, name).frame(width: place.width, height: place.height)
        )
        let window = PlainWindow(
            contentRect: NSRect(
                x: place.minX,
                y: screen.frame.maxY - place.maxY,
                width: place.width,
                height: place.height
            ),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = appearance
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        defer {
            window.contentView = nil
            window.close()
        }
        for _ in 0..<40 where !player.hasSpeech { try await pump(0.1) }
        try #require(player.hasSpeech, "\(name): no speech in the timeline")
        try note("\(name): the window is open")
        try await click(CGPoint(x: place.minX + 400, y: place.minY + 30))
        try note("\(name): in front \(app.isActive), has the keyboard \(window.isKeyWindow)")
        #expect(panel.timelineKey(46))
        try #require(player.sound == .asking)
        try await pump(0.8)
        try photograph(place, to: folder.appendingPathComponent("\(name)-1-asked.png"))
        try await press(48)
        try photograph(place, to: folder.appendingPathComponent("\(name)-2-tab.png"))
        try note("\(name): after Tab the sound is \(player.sound)")
        try await press(49)
        try photograph(place, to: folder.appendingPathComponent("\(name)-3-space.png"))
        try note("\(name): after Tab and Space the sound is \(player.sound)")
        #expect(player.sound == .on, "\(name)")
    }
}

@MainActor
private var looks: [(String, NSAppearance?)] {
    [
        ("clear-light", NSAppearance(named: .aqua)), ("clear-dark", NSAppearance(named: .darkAqua)),
        ("deepWater", WindowTheme.deepWater.appearance),
        ("sunrise", WindowTheme.sunrise.appearance),
        ("prism", WindowTheme.prism.appearance),
    ]
}

@MainActor
private func dressed(_ view: some View, _ name: String) -> some View {
    let theme = WindowTheme(rawValue: name) ?? .clear
    return view.modifier(ThemedWindow(theme: theme))
        .environment(\.calmGlass, theme.look == nil ? nil : false)
}

@MainActor
@Test(
    .enabled(if: ProcessInfo.processInfo.environment["RECALL_THEME_KEYS"] != nil),
    .timeLimit(.minutes(5))
)
func theThemePageFollowsTheDay() async throws {
    let folder = URL(
        fileURLWithPath: try #require(ProcessInfo.processInfo.environment["RECALL_THEME_KEYS"])
    )
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = NSApplication.shared
    let suite = "recall-theme-day-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: WindowTheme.dayKey)
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let settings = SettingsModel(
        dataDirectory: fixture.context.dataDirectory,
        usage: { nil },
        handle: { _ in }
    )
    settings.section = .theme
    let size = NSSize(width: 720, height: 490)
    for theme in [WindowTheme.sunrise, .sky, .goldenHour, .dusk, .night] {
        let host = NSHostingView(
            rootView: SettingsView(model: settings, back: {})
                .environment(\.windowTheme, theme)
                .modifier(ThemedWindow(theme: theme))
                .frame(width: size.width, height: size.height)
                .defaultAppStorage(defaults)
                .environment(\.displayScale, 2)
                .environment(\.calmGlass, false)
        )
        host.frame = NSRect(origin: .zero, size: size)
        let window = ActiveWindow(
            contentRect: host.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = theme.appearance
        window.contentView = host
        defer {
            window.contentView = nil
            window.close()
        }
        for _ in 0..<160 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(!window.isVisible)
        let plain = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: 1440,
                pixelsHigh: 980,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        let bitmap = try #require(plain.retagging(with: .sRGB))
        bitmap.size = size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:]))
            .write(to: folder.appendingPathComponent("day-\(theme.rawValue).png"))
    }
}

private final class ActiveWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    @objc(_hasActiveAppearance) func hasActiveAppearance() -> Bool { true }
    @objc(hasKeyAppearance) func hasKeyAppearance() -> Bool { true }
    @objc(hasMainAppearance) func hasMainAppearance() -> Bool { true }
}
