import SwiftUI

private struct SoundAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct SoundTrigger: ViewModifier {
    let asking: Bool
    @FocusState private var focused: Bool
    @AccessibilityFocusState private var reading: Bool

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .accessibilityFocused($reading)
            .anchorPreference(key: SoundAnchor.self, value: .bounds) { $0 }
            .onChange(of: asking) {
                if !asking {
                    focused = true
                    reading = true
                }
            }
    }
}

extension View {
    func soundTrigger(asking: Bool) -> some View {
        modifier(SoundTrigger(asking: asking))
    }

    func soundConfirmation(
        lines: [String]?,
        identifier: String,
        cancel: @escaping () -> Void,
        allow: @escaping () -> Void
    ) -> some View {
        self
            .disabled(lines != nil)
            .accessibilityHidden(lines != nil)
            .allowsHitTesting(lines == nil)
            .overlayPreferenceValue(SoundAnchor.self) { anchor in
                if let lines {
                    GeometryReader { proxy in
                        let trigger =
                            anchor.map { proxy[$0] }
                            ?? CGRect(
                                x: proxy.size.width / 2,
                                y: proxy.size.height / 2,
                                width: 0,
                                height: 0
                            )
                        let placement = SoundPlacement(trigger: trigger, size: proxy.size)
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture(perform: cancel)
                            .accessibilityHidden(true)
                            .overlay(alignment: placement.above ? .bottomLeading : .topLeading) {
                                SoundConfirmation(
                                    lines: lines,
                                    identifier: identifier,
                                    above: placement.above,
                                    cancel: cancel,
                                    allow: allow
                                )
                                .id(lines)
                                .frame(width: placement.width)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.leading, placement.x)
                                .padding(
                                    placement.above ? .bottom : .top,
                                    placement.above ? proxy.size.height - placement.y : placement.y
                                )
                            }
                    }
                }
            }
    }
}

struct SoundPlacement {
    let above: Bool
    let width: CGFloat
    let x: CGFloat
    let y: CGFloat

    init(trigger: CGRect, size: CGSize) {
        above = trigger.midY >= size.height / 2
        width = min(368, max(0, size.width - 24))
        x = min(max(12, trigger.midX - 88), size.width - width - 12)
        y = above ? min(size.height - 12, trigger.minY - 8) : max(12, trigger.maxY + 8)
    }
}

struct SoundConfirmation: View {
    let lines: [String]
    let identifier: String
    let above: Bool
    let cancel: () -> Void
    let allow: () -> Void

    enum Choice {
        case cancel
        case play
    }

    @FocusState private var focused: Choice?
    @AccessibilityFocusState private var reading: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !above { buttons }
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(lines.joined(separator: "\n"))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(identifier + ".warning")
                    .accessibilitySortPriority(2)
                    .accessibilityFocused($reading)
            }
            if above { buttons }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.14))
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier + ".ask")
        .onKeyPress(.return, phases: .down) { press in
            guard press.modifiers.isEmpty else { return .ignored }
            return activate(focused)
        }
        .onAppear {
            focused = .cancel
            reading = true
        }
    }

    func activate(_ choice: Choice?) -> KeyPress.Result {
        switch choice {
        case .cancel: cancel()
        case .play: allow()
        case nil: return .ignored
        }
        return .handled
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button("Cancel", action: cancel)
                .focused($focused, equals: .cancel)
                .accessibilitySortPriority(1)
                .accessibilityIdentifier(identifier + ".cancel")
            Button("Play Sound", action: allow)
                .buttonStyle(.borderedProminent)
                .focused($focused, equals: .play)
                .accessibilityIdentifier(identifier + ".allow")
        }
        .controlSize(.small)
        .fixedSize()
    }
}
