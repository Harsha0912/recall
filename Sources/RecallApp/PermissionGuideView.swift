import AppKit
import SwiftUI

struct PermissionGuideView: View {
    let model: PermissionGuideModel
    let width: CGFloat
    let onDragEnd: (Bool, NSPoint) -> Void
    let onClose: () -> Void

    private var isWide: Bool { width >= PermissionGuidePlacement.wide }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(model.title)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("Close")
                .accessibilityLabel("Close")
            }
            if model.showsTile { tile }
            if model.stage == .steps { steps }
            Text(model.detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.showsTile {
                Button(model.stepsButton, action: model.showSteps)
                    .controlSize(.small)
                    .opacity(model.stage == .dragging ? 0 : 1)
            } else if model.stage == .steps {
                Button("Back to dragging", action: model.showDrag)
                    .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: width, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.separator))
    }

    private var tile: some View {
        Group {
            if isWide {
                HStack(spacing: 12) { tileContents }
            } else {
                VStack(spacing: 8) { tileContents }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: isWide ? .leading : .center)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .overlay(PermissionGuideDrag(model: model, onEnd: onDragEnd))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(model.name), drag into the list")
        .accessibilityHint("Without a mouse, choose Can’t drag it?")
    }

    @ViewBuilder private var tileContents: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: model.bundle.path))
            .resizable()
            .frame(width: 48, height: 48)
        Text(model.name).font(.title3.weight(.medium))
        if isWide { Spacer(minLength: 0) }
        PermissionGuideArrow(side: model.side, moves: model.showsArrow)
            .opacity(model.stage == .drag ? 1 : 0)
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(model.steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                    Text(step).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

struct PermissionGuideArrow: View {
    let side: PermissionGuidePlacement.Side
    let moves: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if moves, !reduceMotion {
            PhaseAnimator([0.0, 1.0, 2.0]) { phase in
                arrow
                    .offset(offset(at: phase))
                    .opacity(phase == 1 ? 1 : 0.15)
            } animation: { phase in
                switch phase {
                case 1: .easeOut(duration: 0.7)
                case 2: .easeIn(duration: 0.5).delay(0.5)
                default: .linear(duration: 0.01).delay(0.2)
                }
            }
        } else {
            arrow
        }
    }

    private var arrow: some View {
        Image(systemName: symbol)
            .font(.system(size: 30, weight: .bold))
            .foregroundStyle(.tint)
            .frame(width: 44, height: 44)
            .accessibilityHidden(true)
    }

    private var symbol: String {
        switch side {
        case .below: "arrow.up"
        case .above: "arrow.down"
        case .right: "arrow.left"
        case .left, .overSidebar: "arrow.right"
        }
    }

    private func offset(at phase: Double) -> CGSize {
        let distance = 10 - phase * 10
        return switch side {
        case .below: CGSize(width: 0, height: distance)
        case .above: CGSize(width: 0, height: -distance)
        case .right: CGSize(width: distance, height: 0)
        case .left, .overSidebar: CGSize(width: -distance, height: 0)
        }
    }
}

struct PermissionGuideDrag: NSViewRepresentable {
    let model: PermissionGuideModel
    let onEnd: (Bool, NSPoint) -> Void

    func makeNSView(context: Context) -> PermissionGuideDragView {
        PermissionGuideDragView()
    }

    func updateNSView(_ view: PermissionGuideDragView, context: Context) {
        view.bundle = model.bundle
        view.onBegin = { [model] in model.dragBegan() }
        view.onEnd = onEnd
    }
}

final class PermissionGuideDragView: NSView, NSDraggingSource {
    static let distance: CGFloat = 3
    var bundle: URL?
    var onBegin: () -> Void = {}
    var onEnd: (Bool, NSPoint) -> Void = { _, _ in }
    private var pressed: NSPoint?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func isAccessibilityElement() -> Bool { false }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        pressed = event.locationInWindow
    }

    override func mouseUp(with event: NSEvent) {
        pressed = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed, let bundle else { return }
        let point = event.locationInWindow
        guard hypot(point.x - pressed.x, point.y - pressed.y) >= Self.distance else { return }
        self.pressed = nil
        let size = NSSize(width: 48, height: 48)
        let icon = NSWorkspace.shared.icon(forFile: bundle.path)
        icon.size = size
        let item = NSDraggingItem(pasteboardWriter: bundle as NSURL)
        let local = convert(point, from: nil)
        item.setDraggingFrame(
            NSRect(
                x: local.x - size.width / 2,
                y: local.y - size.height / 2,
                width: size.width,
                height: size.height
            ),
            contents: icon
        )
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        onBegin()
    }

    static func operations(for context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        Self.operations(for: context)
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt point: NSPoint,
        operation: NSDragOperation
    ) {
        onEnd(operation != [], point)
    }
}
