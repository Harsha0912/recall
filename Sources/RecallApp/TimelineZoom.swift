import AppKit
import SwiftUI

struct TimelineZoom: Equatable, Sendable {
    static let fit = TimelineZoom(scale: 1, lead: 0)

    let scale: CGFloat
    let lead: CGFloat
}

enum TimelineZoomGesture: Equatable {
    case hold(Bool)
    case scrub(CGFloat)
    case zoom(CGFloat, at: CGFloat?)
    case pan(CGFloat)
    case edge(CGFloat, at: CGFloat)
    case fit
    case toggle(at: CGFloat)
}

struct TimelineTick: Equatable {
    let x: CGFloat
    let end: CGFloat
    let time: Date
    let seconds: Bool
}

struct TimelineViewport {
    static let shortestSpan: TimeInterval = 1
    static let step: CGFloat = 2
    static let tickSpacing: CGFloat = 80
    static let tickSteps: [TimeInterval] = [
        1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1_800, 3_600, 7_200, 10_800, 21_600, 43_200,
        86_400,
    ]

    let selection: TimelineSelection
    let width: CGFloat
    let zoom: TimelineZoom

    init(selection: TimelineSelection, width: CGFloat, zoom: TimelineZoom = .fit) {
        self.selection = selection
        self.width = width
        let limit = max(1, CGFloat(selection.length / Self.shortestSpan))
        let scale = min(max(zoom.scale.isFinite ? zoom.scale : 1, 1), limit)
        let lead = zoom.lead.isFinite ? zoom.lead : 0
        self.zoom = TimelineZoom(scale: scale, lead: min(max(lead, 0), 1 - 1 / scale))
    }

    var maximum: CGFloat { max(1, CGFloat(selection.length / Self.shortestSpan)) }
    var zoomed: Bool { zoom.scale > 1 }
    var canZoomIn: Bool { width > 0 && zoom.scale < maximum }

    var content: TimelineLayout {
        TimelineLayout(selection: selection, width: width * zoom.scale)
    }

    var shift: CGFloat { zoom.lead * width * zoom.scale }

    func x(offset: TimeInterval) -> CGFloat {
        content.x(offset: offset) - shift
    }

    func offset(x: CGFloat) -> TimeInterval {
        content.offset(x: x + shift)
    }

    func shows(_ offset: TimeInterval) -> Bool {
        let x = x(offset: offset)
        return x >= -0.5 && x <= width + 0.5
    }

    func zooming(by factor: CGFloat, at x: CGFloat) -> TimelineZoom {
        guard width > 0, factor.isFinite, factor > 0 else { return zoom }
        let anchor = offset(x: x)
        let scale = min(max(zoom.scale * factor, 1), maximum)
        let widened = TimelineLayout(selection: selection, width: width * scale)
        let lead = (widened.x(offset: anchor) - x) / (width * scale)
        return settled(TimelineZoom(scale: scale, lead: lead))
    }

    func panning(by points: CGFloat) -> TimelineZoom {
        guard width > 0, zoomed else { return zoom }
        return settled(
            TimelineZoom(scale: zoom.scale, lead: zoom.lead + points / (width * zoom.scale))
        )
    }

    func revealing(_ offset: TimeInterval, at share: CGFloat = 0.5) -> TimelineZoom {
        guard width > 0, zoomed else { return zoom }
        let lead = (content.x(offset: offset) - width * share) / (width * zoom.scale)
        return settled(TimelineZoom(scale: zoom.scale, lead: lead))
    }

    func applying(_ gesture: TimelineZoomGesture, playhead: TimeInterval) -> TimelineZoom {
        let focus = shows(playhead) ? x(offset: playhead) : width / 2
        switch gesture {
        case .hold, .scrub: return zoom
        case .zoom(let factor, let x): return zooming(by: factor, at: x ?? focus)
        case .pan(let points), .edge(let points, _): return panning(by: points)
        case .fit: return .fit
        case .toggle(let x): return zoomed ? .fit : zooming(by: Self.step * Self.step, at: x)
        }
    }

    func following(from old: TimeInterval, to new: TimeInterval) -> TimelineZoom? {
        guard zoomed, !shows(new) else { return nil }
        let continuous = new > old && new - old < 0.5
        guard shows(old) || !continuous else { return nil }
        return revealing(new, at: continuous ? 0.1 : 0.5)
    }

    func ticks(fitted: Bool = false) -> [TimelineTick] {
        guard zoomed || fitted, width > 0 else { return [] }
        let layout = content
        guard layout.scale > 0 else { return [] }
        let step =
            Self.tickSteps.first { CGFloat($0) * layout.scale >= Self.tickSpacing }
            ?? Self.tickSteps[Self.tickSteps.count - 1]
        var ticks: [TimelineTick] = []
        for (index, stretch) in selection.stretches.enumerated() where stretch.duration > 0 {
            let origin = layout.origin(of: index) - shift
            let end = origin + CGFloat(stretch.duration) * layout.scale
            guard end >= 0, origin <= width else { continue }
            let from = max(0, TimeInterval(-origin / layout.scale))
            let to = min(stretch.duration, TimeInterval((width - origin) / layout.scale))
            let zone = TimeInterval(TimeZone.current.secondsFromGMT(for: stretch.start))
            let local = stretch.start.timeIntervalSinceReferenceDate + zone
            var mark = ((local + from) / step).rounded(.up) * step
            while mark - local <= to, ticks.count < 400 {
                let x = origin + CGFloat(mark - local) * layout.scale
                ticks.append(
                    TimelineTick(
                        x: x,
                        end: min(end, width),
                        time: Date(timeIntervalSinceReferenceDate: mark - zone),
                        seconds: step < 60
                    )
                )
                mark += step
            }
        }
        return ticks
    }

    private func settled(_ zoom: TimelineZoom) -> TimelineZoom {
        TimelineViewport(selection: selection, width: width, zoom: zoom).zoom
    }
}

struct TimelineZoomSurface: NSViewRepresentable {
    let zoomed: Bool
    var hover: @MainActor (CGFloat?) -> Void = { _ in }
    let gesture: @MainActor (TimelineZoomGesture) -> Void

    final class Surface: NSView {
        static let edgeSpeed: CGFloat = 0.35
        static let edgeLimit: CGFloat = 60

        var zoomed = false
        var gesture: @MainActor (TimelineZoomGesture) -> Void = { _ in }
        var hover: @MainActor (CGFloat?) -> Void = { _ in }
        private var tracking: NSTrackingArea?
        private(set) var edge: CGFloat = 0
        private var lastScrubX: CGFloat?
        private var monitor: Any?
        private var edgeTask: Task<Void, Never>?

        override var mouseDownCanMoveWindow: Bool { false }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else {
                lastScrubX = nil
                stopEdge()
                return
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.key(event) else { return event }
                return nil
            }
        }

        func key(_ event: NSEvent) -> Bool {
            guard let window, event.window === window,
                (window as? SearchWindow)?.model?.settings == nil,
                (window.firstResponder as? NSTextView)?.hasMarkedText() != true,
                event.modifierFlags.intersection([.command, .control, .option]).isEmpty
            else { return false }
            switch event.keyCode {
            case 24, 69: gesture(.zoom(TimelineViewport.step, at: nil))
            case 27, 78: gesture(.zoom(1 / TimelineViewport.step, at: nil))
            case 29, 82: gesture(.fit)
            default: return false
            }
            return true
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self
            )
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) { hover(clamped(location(of: event))) }

        override func mouseMoved(with event: NSEvent) { hover(clamped(location(of: event))) }

        override func mouseExited(with event: NSEvent) { hover(nil) }

        override func mouseDown(with event: NSEvent) {
            hover(nil)
            gesture(.hold(true))
            drag(to: location(of: event))
        }

        override func mouseDragged(with event: NSEvent) {
            drag(to: location(of: event))
        }

        override func mouseUp(with event: NSEvent) {
            stopEdge()
            let x = clamped(location(of: event))
            if let lastScrubX, x != lastScrubX { gesture(.scrub(x)) }
            lastScrubX = nil
            gesture(.hold(false))
        }

        override func scrollWheel(with event: NSEvent) {
            let lines: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
            let modified = !event.modifierFlags.intersection([.command, .option]).isEmpty
            if modified {
                let delta = event.scrollingDeltaY * lines
                guard delta != 0 else { return }
                gesture(.zoom(exp(delta / 100), at: location(of: event)))
                return
            }
            guard zoomed else {
                super.scrollWheel(with: event)
                return
            }
            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY
            let delta = abs(dx) >= abs(dy) ? dx : dy
            guard delta != 0 else { return }
            gesture(.pan(-delta * lines))
        }

        override func magnify(with event: NSEvent) {
            gesture(.zoom(1 + event.magnification, at: location(of: event)))
        }

        override func smartMagnify(with event: NSEvent) {
            gesture(.toggle(at: location(of: event)))
        }

        func edgeStep() {
            guard edge != 0 else { return }
            let speed = min(max(edge * Self.edgeSpeed, -Self.edgeLimit), Self.edgeLimit)
            gesture(.edge(speed, at: edge < 0 ? 0 : bounds.width))
        }

        private func location(of event: NSEvent) -> CGFloat {
            convert(event.locationInWindow, from: nil).x
        }

        private func clamped(_ x: CGFloat) -> CGFloat {
            min(max(x, 0), bounds.width)
        }

        private func drag(to x: CGFloat) {
            let position = clamped(x)
            edge = x - position
            lastScrubX = position
            gesture(.scrub(position))
            guard edge != 0, zoomed else {
                stopEdge()
                return
            }
            guard edgeTask == nil else { return }
            edgeTask = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                    guard let self, self.edge != 0 else { return }
                    self.edgeStep()
                }
            }
        }

        private func stopEdge() {
            edge = 0
            edgeTask?.cancel()
            edgeTask = nil
        }
    }

    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        view.zoomed = zoomed
        view.hover = hover
        view.gesture = gesture
        return view
    }

    func updateNSView(_ view: Surface, context: Context) {
        view.zoomed = zoomed
        view.hover = hover
        view.gesture = gesture
    }

    static func dismantleNSView(_ view: Surface, coordinator: ()) {
        view.gesture = { _ in }
        view.hover = { _ in }
    }
}
