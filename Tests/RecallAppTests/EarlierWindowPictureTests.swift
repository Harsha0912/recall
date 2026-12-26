import AppKit
import Foundation
import RecallCore
import RecallKit
import RecallStorage
import SwiftUI
import Testing

@testable import RecallApp

private struct EarlierWindow: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var solid

    func body(content: Content) -> some View {
        content
            .background {
                if solid {
                    Color(nsColor: .windowBackgroundColor)
                } else {
                    Rectangle().fill(.regularMaterial)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: PanelMetrics.corner, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: PanelMetrics.corner, style: .continuous)
                    .strokeBorder(.primary.opacity(0.16))
                    .allowsHitTesting(false)
            }
    }
}

private final class ActiveWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    @objc(_hasActiveAppearance) func hasActiveAppearance() -> Bool { true }
    @objc(hasKeyAppearance) func hasKeyAppearance() -> Bool { true }
    @objc(hasMainAppearance) func hasMainAppearance() -> Bool { true }
}

private final class SelectedRow: NSView {
    var isStrong = false

    override func draw(_ dirtyRect: NSRect) {
        let gray = NSColor.unemphasizedSelectedContentBackgroundColor
        (isStrong ? NSColor.selectedContentBackgroundColor : gray).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }
}

@MainActor
private func drawSelectedRows(in view: NSView) {
    for part in view.subviews {
        if let effect = part as? NSVisualEffectView, effect.material == .selection {
            guard !effect.isHidden else { continue }
            let row = SelectedRow(frame: effect.frame)
            row.isStrong = effect.isEmphasized
            view.addSubview(row, positioned: .below, relativeTo: effect)
            effect.isHidden = true
        } else {
            drawSelectedRows(in: part)
        }
    }
}

@MainActor
private func sharpBitmap(of view: NSView) throws -> NSBitmapImageRep {
    let size = view.bounds.size
    let bitmap = try #require(
        NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * 2),
            pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
    )
    let sharp = try #require(bitmap.retagging(with: .sRGB))
    sharp.size = size
    return sharp
}

@MainActor
private func photograph(_ window: NSWindow, to file: URL) async throws {
    let screen = try #require(NSScreen.screens.first)
    let place = NSPoint(x: 200, y: 120)
    window.setFrameTopLeftPoint(NSPoint(x: place.x, y: screen.frame.maxY - place.y))
    window.orderFrontRegardless()
    try await Task.sleep(for: .milliseconds(600))
    let size = window.frame.size
    let camera = Process()
    camera.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    camera.arguments = [
        "-x", "-R\(Int(place.x)),\(Int(place.y)),\(Int(size.width)),\(Int(size.height))",
        file.path,
    ]
    try camera.run()
    camera.waitUntilExit()
    #expect(camera.terminationStatus == 0)
}

@MainActor
@Test(
    .enabled(if: ProcessInfo.processInfo.environment["RECALL_THEME_PICTURES"] != nil),
    .timeLimit(.minutes(30))
)
func earlierWindowsDrawInMemory() async throws {
    let folder = URL(
        fileURLWithPath: try #require(ProcessInfo.processInfo.environment["RECALL_THEME_PICTURES"])
    )
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = NSApplication.shared
    let suite = "recall-theme-pictures-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let isOnScreen = ProcessInfo.processInfo.environment["RECALL_THEME_SCREEN"] != nil
    let isGlass = ProcessInfo.processInfo.environment["RECALL_THEME_GLASS"] != nil
    let workspace = NSWorkspace.shared
    var times = [
        "Reduce Transparency: \(workspace.accessibilityDisplayShouldReduceTransparency)",
        "Increase Contrast: \(workspace.accessibilityDisplayShouldIncreaseContrast)",
    ]

    func draw(
        _ name: String,
        _ look: NSAppearance.Name,
        _ view: some View,
        at size: NSSize = NSSize(width: 720, height: 490)
    ) async throws {
        guard !isOnScreen || ["search", "settings", "timeline"].contains(name) else { return }
        let host = NSHostingView(
            rootView: view.frame(width: size.width, height: size.height)
                .defaultAppStorage(defaults)
                .environment(\.displayScale, 2)
                .transformEnvironment(\._accessibilityReduceTransparency) { solid in
                    if isGlass { solid = false }
                }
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
        window.appearance = NSAppearance(named: look)
        window.contentView = host
        defer {
            window.contentView = nil
            window.close()
        }
        for _ in 0..<14 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(!window.isVisible)
        let mode = look == .aqua ? "light" : "dark"
        let file = folder.appendingPathComponent("clear-\(name)-\(mode).png")
        if isOnScreen { return try await photograph(window, to: file) }
        drawSelectedRows(in: host)
        let bitmap = try sharpBitmap(of: host)
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: file)
    }

    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let words = [
        ("Safari", "Synthetic guest house, 120 a night, breakfast included"),
        ("Notes", "Synthetic trip plan: book a room, ask about a late check-in"),
        ("Mail", "Synthetic message: does this week work for everyone?"),
        ("Safari", "Synthetic hotel list, rooms next to the garden"),
    ]
    var items: [SearchItem] = []
    for (index, word) in words.enumerated() {
        items.append(
            try fixture.moment(
                Double(index) * 60,
                updated: Double(index) * 60 + 30,
                app: word.0,
                text: word.1
            )
        )
    }
    items.append(try fixture.speech(75, length: 8, text: "Synthetic speech about a room."))
    let long = try fixture.moment(
        600,
        updated: 630,
        app: "Notes",
        text: (1...40).map { "Synthetic line \($0) about a quiet room next to the garden." }
            .joined(separator: "\n")
    )
    let settings = SettingsModel(
        dataDirectory: fixture.context.dataDirectory,
        usage: { nil },
        handle: { _ in }
    )
    for look in [NSAppearance.Name.aqua, .darkAqua] {
        do {
            let model = SearchPanelModel()
            model.accept(SearchResponse(items: items, mode: .keyword), for: model.request)
            try await draw(
                "search",
                look,
                SearchPanelView(
                    model: model,
                    marks: model.marks,
                    canAccess: { _ in true },
                    dismiss: {}
                )
            )
            try await draw(
                "settings",
                look,
                SettingsView(model: settings, back: {})
                    .modifier(EarlierWindow())
            )
            let marked = SearchPanelModel()
            marked.accept(SearchResponse(items: items, mode: .keyword), for: marked.request)
            marked.marks.toggle(at: 1)
            marked.marks.toggle(at: 2)
            marked.selection = 1
            try await draw(
                "marked",
                look,
                SearchPanelView(
                    model: marked,
                    marks: marked.marks,
                    canAccess: { _ in true },
                    dismiss: {}
                )
            )
            try await draw(
                "moment",
                look,
                MomentDetail(
                    item: long,
                    context: fixture.context,
                    request: SearchRequest(query: "room", limit: 40),
                    canAccess: { true },
                    onBack: {}
                )
                .modifier(EarlierWindow())
            )
            try await draw(
                "small",
                look,
                SettingsView(model: settings, back: {})
                    .modifier(EarlierWindow()),
                at: PanelPlaces.least
            )
            settings.section = .first
            let player = TimelinePlayerModel()
            try await draw(
                "timeline",
                look,
                MomentTimeline(
                    items: items,
                    context: fixture.context,
                    canAccess: { true },
                    onBack: {},
                    player: player
                )
                .modifier(EarlierWindow())
            )
            player.stop()
        }
    }
    let data = fixture.context.dataDirectory
    for app in ["com.apple.TextEdit", "com.example.synthetic"] {
        _ = try ConfigFile.setAppHide(app, duration: .always, dataDirectory: data)
    }
    for entry in [ExclusionEntry.app("com.apple.TextEdit"), .site("synthetic.example")] {
        _ = try ConfigFile.setExclusion(entry, on: true, dataDirectory: data)
    }
    for look in [NSAppearance.Name.aqua, .darkAqua] {
        for section in [
            SettingsSection.sound, .neverRecorded, .aiApps, .hiddenApps, .shortcuts, .general,
            .diagnostics, .developer,
        ] {
            settings.section = section
            settings.refresh()
            try await draw(
                "page-\(section)",
                look,
                SettingsView(model: settings, back: {})
                    .modifier(EarlierWindow())
            )
        }
    }
    try times.joined(separator: "\n").write(
        to: folder.appendingPathComponent("times.txt"),
        atomically: true,
        encoding: .utf8
    )
}
