import AppKit

@MainActor
enum StatusIconImage {
    static let side: CGFloat = 18

    static func make(_ icon: StatusIconModel) -> NSImage? {
        let mark = icon.showsCallMark ? callMark() : nil
        let gap: CGFloat = 1
        let width = side + (mark.map { gap + $0.size.width } ?? 0)
        let image = NSImage(size: NSSize(width: width, height: side), flipped: false) { _ in
            RecallMark.draw(icon.glyph, in: NSRect(x: 0, y: 0, width: side, height: side))
            if let mark {
                let origin = NSPoint(x: side + gap, y: side - mark.size.height)
                mark.draw(in: NSRect(origin: origin, size: mark.size))
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = icon.tooltip
        return image
    }

    private static func callMark() -> NSImage? {
        NSImage(systemSymbolName: StatusIconModel.callMarkSymbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
    }
}

enum RecallMark {
    static func draw(_ glyph: StatusIconModel.Glyph, in rect: NSRect) {
        let unit = rect.width / 18
        let center = NSPoint(x: rect.midX, y: rect.midY)
        NSColor.black.set()
        drawLoop(center: center, unit: unit)
        drawGlyph(glyph, center: center, unit: unit)
    }

    private static func drawLoop(center: NSPoint, unit: CGFloat) {
        let radius = 7 * unit
        let loop = NSBezierPath()
        loop.appendArc(withCenter: center, radius: radius, startAngle: 130, endAngle: 50)
        loop.lineWidth = 1.6 * unit
        loop.lineCapStyle = .round
        loop.stroke()
        let tipAngle = CGFloat.pi * 130 / 180
        let tip = NSPoint(
            x: center.x + radius * cos(tipAngle),
            y: center.y + radius * sin(tipAngle)
        )
        let head = NSBezierPath()
        head.move(to: NSPoint(x: tip.x - 3.4 * unit, y: tip.y + 0.4 * unit))
        head.line(to: NSPoint(x: tip.x + 0.9 * unit, y: tip.y + 2.6 * unit))
        head.line(to: NSPoint(x: tip.x + 1.3 * unit, y: tip.y - 2.2 * unit))
        head.close()
        head.fill()
    }

    private static func drawGlyph(_ glyph: StatusIconModel.Glyph, center: NSPoint, unit: CGFloat) {
        switch glyph {
        case .recording:
            dot(at: center, radius: 2.8 * unit)
        case .paused:
            for side in [-1.0, 1.0] {
                bar(
                    NSRect(
                        x: center.x + CGFloat(side) * 1.7 * unit - 0.9 * unit,
                        y: center.y - 3 * unit,
                        width: 1.8 * unit,
                        height: 6 * unit
                    ),
                    unit: unit
                )
            }
        case .starting:
            for step in [-1.0, 0, 1.0] {
                dot(
                    at: NSPoint(x: center.x + CGFloat(step) * 2.6 * unit, y: center.y),
                    radius: unit
                )
            }
        case .away:
            bar(
                NSRect(
                    x: center.x - 2.6 * unit,
                    y: center.y - 3 * unit,
                    width: 5.2 * unit,
                    height: 3.8 * unit
                ),
                unit: unit
            )
            let shackle = NSBezierPath()
            shackle.appendArc(
                withCenter: NSPoint(x: center.x, y: center.y + 0.8 * unit),
                radius: 1.7 * unit,
                startAngle: 0,
                endAngle: 180
            )
            shackle.lineWidth = 1.2 * unit
            shackle.stroke()
        case .needsPermission:
            bar(
                NSRect(
                    x: center.x - 0.9 * unit,
                    y: center.y - 0.8 * unit,
                    width: 1.8 * unit,
                    height: 4.4 * unit
                ),
                unit: unit
            )
            dot(at: NSPoint(x: center.x, y: center.y - 2.9 * unit), radius: 1.05 * unit)
        case .error:
            let cross = NSBezierPath()
            let reach = 2.6 * unit
            cross.move(to: NSPoint(x: center.x - reach, y: center.y - reach))
            cross.line(to: NSPoint(x: center.x + reach, y: center.y + reach))
            cross.move(to: NSPoint(x: center.x - reach, y: center.y + reach))
            cross.line(to: NSPoint(x: center.x + reach, y: center.y - reach))
            cross.lineWidth = 1.7 * unit
            cross.lineCapStyle = .round
            cross.stroke()
        }
    }

    private static func dot(at center: NSPoint, radius: CGFloat) {
        NSBezierPath(
            ovalIn: NSRect(
                x: center.x - radius,
                y: center.y - radius,
                width: radius * 2,
                height: radius * 2
            )
        ).fill()
    }

    private static func bar(_ rect: NSRect, unit: CGFloat) {
        NSBezierPath(roundedRect: rect, xRadius: 0.6 * unit, yRadius: 0.6 * unit).fill()
    }
}
