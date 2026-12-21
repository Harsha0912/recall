import AppKit
import RecallKit
import SwiftUI

@MainActor
final class TimelineSession {
    static let recentSeconds: TimeInterval = 30

    let items: [SearchItem]
    let canAccess: @MainActor () -> Bool
    let player: TimelinePlayerModel
    var requestSelectionFrames: (@MainActor () -> Void)?

    init(
        items: [SearchItem],
        canAccess: @escaping @MainActor () -> Bool,
        player: TimelinePlayerModel
    ) {
        self.items = items
        self.canAccess = canAccess
        self.player = player
    }

    var isRecent: Bool { items.isEmpty }
}

extension SearchPanelModel {
    func showTimeline(
        _ items: [SearchItem],
        canAccess: @escaping @MainActor () -> Bool = { true },
        player: TimelinePlayerModel = TimelinePlayerModel()
    ) {
        guard !items.isEmpty else { return }
        timeline?.player.stop()
        player.audio = { [weak self] in self?.audioCapture ?? .unknown }
        timeline = TimelineSession(items: items, canAccess: canAccess, player: player)
    }

    @discardableResult
    func showRecent(player: TimelinePlayerModel = TimelinePlayerModel()) -> TimelineSession? {
        guard settings == nil, search != nil else { return nil }
        if let timeline, timeline.isRecent { return timeline }
        timeline?.player.stop()
        player.audio = { [weak self] in self?.audioCapture ?? .unknown }
        player.configureRecent(seconds: TimelineSession.recentSeconds)
        let session = TimelineSession(items: [], canAccess: { true }, player: player)
        timeline = session
        return session
    }

    func gate(
        _ session: TimelineSession,
        access: @escaping @MainActor () -> Bool
    ) -> @MainActor () -> Bool {
        { [weak self] in
            guard let self else { return false }
            guard self.timeline === session else { return false }
            if session.canAccess() && access() { return true }
            if session.isRecent {
                Task { @MainActor [weak self] in
                    guard let self, self.timeline === session else { return }
                    self.closeTimeline()
                }
            }
            return false
        }
    }

    func closeTimeline() {
        guard let timeline else { return }
        timeline.player.stop()
        self.timeline = nil
        focus += 1
    }

    func timelineKey(_ code: UInt16) -> Bool {
        guard let timeline else { return false }
        switch code {
        case 53:
            if timeline.player.sound == .asking {
                timeline.player.cancelSound()
            } else {
                closeTimeline()
            }
        case 48: return false
        default: timeline.player.key(code)
        }
        return true
    }
}

extension TimelinePlayerModel {
    func key(_ code: UInt16) {
        switch code {
        case 49, 40: togglePlayback()
        case 123: step(by: -1)
        case 124: step(by: 1)
        case 126: stepLine(-1)
        case 125: stepLine(1)
        case 115: seek(to: 0)
        case 119: if recent == nil { seek(to: .greatestFiniteMagnitude) } else { goLive() }
        case 3: expanded.toggle()
        case 46: toggleSound()
        case 37: goLive()
        default: break
        }
    }
}

struct TimelineWindowSize: NSViewRepresentable {
    static let expandedSize = NSSize(width: 1180, height: 780)

    let expanded: Bool

    static func frame(_ size: NSSize, around frame: NSRect, within visible: NSRect) -> NSRect {
        let width = min(size.width, max(0, visible.width - 20))
        let height = min(size.height, max(0, visible.height - 20))
        let x = min(max(frame.midX - width / 2, visible.minX + 10), visible.maxX - 10 - width)
        let y = min(max(frame.midY - height / 2, visible.minY + 10), visible.maxY - 10 - height)
        return NSRect(x: x, y: y, width: width, height: height).integral
    }

    final class Anchor: NSView {
        var visible: @MainActor (NSWindow) -> NSRect? = { $0.screen?.visibleFrame }
        private var compact: NSSize?
        var expanded = false {
            didSet { apply() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            guard let window, let visible = visible(window) else { return }
            if expanded, compact == nil {
                compact = window.frame.size
                window.setFrame(
                    TimelineWindowSize.frame(
                        TimelineWindowSize.expandedSize,
                        around: window.frame,
                        within: visible
                    ),
                    display: true
                )
            } else if !expanded, let size = compact {
                compact = nil
                window.setFrame(
                    TimelineWindowSize.frame(size, around: window.frame, within: visible),
                    display: true
                )
            }
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        if view.expanded != expanded { view.expanded = expanded }
    }

    static func dismantleNSView(_ view: Anchor, coordinator: ()) {
        view.expanded = false
    }
}

struct TimelineScrubSurface: NSViewRepresentable {
    let scrub: @MainActor (CGFloat) -> Void

    final class Surface: NSView {
        var scrub: @MainActor (CGFloat) -> Void = { _ in }

        override var mouseDownCanMoveWindow: Bool { false }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            scrub(convert(event.locationInWindow, from: nil).x)
        }

        override func mouseDragged(with event: NSEvent) {
            scrub(convert(event.locationInWindow, from: nil).x)
        }
    }

    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        view.scrub = scrub
        return view
    }

    func updateNSView(_ view: Surface, context: Context) {
        view.scrub = scrub
    }
}
