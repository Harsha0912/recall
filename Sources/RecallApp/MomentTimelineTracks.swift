import SwiftUI

extension TimelineTrack {
    var color: Color {
        switch self {
        case .screen: .blue
        case .microphone: .indigo
        case .system: .teal
        }
    }
}

enum TimelineClock {
    static func elapsed(_ seconds: TimeInterval) -> String {
        let whole = Int(max(0, seconds).rounded(.down))
        return "\(whole / 60):" + String(whole % 60 + 100).dropFirst()
    }

    static func skipped(_ seconds: TimeInterval) -> String {
        let whole = Int(max(0, seconds).rounded())
        if whole < 60 { return "\(whole)s" }
        if whole < 3_600 { return "\(whole / 60)m" }
        if whole < 86_400 { return "\(whole / 3_600)h" }
        return "\(whole / 86_400)d"
    }
}

@MainActor
struct MomentTimelineTracks: View {
    let evidence: TimelineEvidence
    let offset: TimeInterval
    let silent: Set<TimelineSource>
    let seek: @MainActor (TimeInterval) -> Void
    let step: @MainActor (TimeInterval) -> Void

    private static let lane: CGFloat = 15
    private static let spacing: CGFloat = 4
    private static let ruler: CGFloat = 12

    private static var height: CGFloat {
        ruler + lane * CGFloat(TimelineTrack.allCases.count)
            + spacing * CGFloat(TimelineTrack.allCases.count)
    }

    private static func top(_ track: TimelineTrack) -> CGFloat {
        ruler + spacing + CGFloat(track.rawValue) * (lane + spacing)
    }

    var summary: String {
        guard let place = evidence.selection.place(at: offset) else { return "" }
        let stretch = evidence.selection.stretches[place.stretch]
        let length = TimelineClock.elapsed(evidence.selection.length)
        var parts = [
            "\(TimelineClock.elapsed(offset)) of \(length)",
            place.time.formatted(date: .omitted, time: .standard),
        ]
        let speaking = stretch.periods.filter {
            $0.source.track != .screen && $0.contains(place.time)
        }
        parts += speaking.map {
            silent.contains($0.source)
                ? "\($0.source.track.name) audio unavailable" : $0.source.track.name
        }
        if evidence.frame(at: place) == nil { parts.append("no saved frame") }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: Self.spacing) {
                ForEach(TimelineTrack.allCases, id: \.self) { track in
                    Label(track.name, systemImage: track.symbol)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(height: Self.lane)
                }
            }
            .padding(.top, Self.ruler + Self.spacing)
            .frame(width: 96, alignment: .leading)
            .accessibilityHidden(true)
            GeometryReader { proxy in
                let layout = TimelineLayout(selection: evidence.selection, width: proxy.size.width)
                ZStack(alignment: .topLeading) {
                    Canvas { context, _ in draw(in: &context, layout: layout) }
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.primary)
                        .frame(width: 2, height: Self.height - Self.ruler)
                        .offset(x: layout.x(offset: offset) - 1, y: Self.ruler)
                        .allowsHitTesting(false)
                }
                .overlay(TimelineScrubSurface { seek(layout.offset(x: $0)) })
            }
            .frame(height: Self.height)
            .accessibilityElement()
            .accessibilityLabel("Playhead")
            .accessibilityValue(summary)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: step(1)
                case .decrement: step(-1)
                @unknown default: break
                }
            }
            .accessibilityIdentifier("recall.search.timeline.playhead")
        }
    }

    private func draw(in context: inout GraphicsContext, layout: TimelineLayout) {
        for (index, stretch) in evidence.selection.stretches.enumerated() {
            let origin = layout.origin(of: index)
            let width = CGFloat(stretch.length) * layout.scale
            if let skipped = evidence.selection.skipped(before: index) {
                gap(skipped, endingAt: origin, width: layout.gap, in: &context)
            }
            let frames = evidence.frames[index]
            for track in TimelineTrack.allCases {
                let rect = CGRect(x: origin, y: Self.top(track), width: width, height: Self.lane)
                let path = Path(roundedRect: rect, cornerRadius: 3)
                if track == .screen, frames.isEmpty {
                    hatch(rect, color: .primary.opacity(0.28), in: &context)
                    context.stroke(
                        path,
                        with: .color(.primary.opacity(0.3)),
                        style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                    )
                } else {
                    let tint = track == .screen ? track.color.opacity(0.22) : .primary.opacity(0.06)
                    context.fill(path, with: .color(tint))
                }
            }
            for frame in frames {
                let span = layout.span(
                    from: frame.record.capturedAt,
                    to: frame.record.capturedAt,
                    in: index
                )
                let tick = CGRect(
                    x: min(span.lowerBound, origin + width - 1),
                    y: Self.top(.screen) + Self.lane - 4,
                    width: 1,
                    height: 4
                )
                context.fill(Path(tick), with: .color(TimelineTrack.screen.color.opacity(0.7)))
            }
            for period in stretch.periods {
                let track = period.source.track
                let span = layout.span(from: period.start, to: period.end, in: index)
                let rect = CGRect(
                    x: span.lowerBound,
                    y: Self.top(track),
                    width: max(3, span.upperBound - span.lowerBound),
                    height: Self.lane
                )
                let path = Path(roundedRect: rect, cornerRadius: 3)
                if silent.contains(period.source) {
                    hatch(rect, color: track.color.opacity(0.6), in: &context)
                    context.stroke(
                        path,
                        with: .color(track.color),
                        style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                    )
                } else {
                    context.fill(path, with: .color(track.color.opacity(0.85)))
                }
            }
        }
    }

    private func gap(
        _ skipped: TimeInterval,
        endingAt x: CGFloat,
        width: CGFloat,
        in context: inout GraphicsContext
    ) {
        let inset = min(2, width / 4)
        let rect = CGRect(
            x: x - width + inset,
            y: Self.ruler + Self.spacing,
            width: width - inset * 2,
            height: Self.height - Self.ruler - Self.spacing
        )
        hatch(rect, color: .primary.opacity(0.16), in: &context)
        guard width >= TimelineLayout.gapWidth else { return }
        context.draw(
            Text(TimelineClock.skipped(skipped))
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary),
            at: CGPoint(x: rect.midX, y: Self.ruler / 2)
        )
    }

    private func hatch(_ rect: CGRect, color: Color, in context: inout GraphicsContext) {
        var clipped = context
        clipped.clip(to: Path(roundedRect: rect, cornerRadius: 3))
        var lines = Path()
        var x = rect.minX - rect.height
        while x < rect.maxX {
            lines.move(to: CGPoint(x: x, y: rect.maxY))
            lines.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            x += 5
        }
        clipped.stroke(lines, with: .color(color), lineWidth: 1)
    }
}
