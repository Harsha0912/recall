import CoreGraphics

struct PermissionGuidePlacement: Equatable {
    enum Side: Equatable {
        case below, above, right, left, overSidebar
    }

    static let gap: CGFloat = 10
    static let sidebarWidth: CGFloat = 215
    static let wide: CGFloat = 440
    static let narrow: CGFloat = 200

    let side: Side
    let frame: CGRect

    static func width(for side: Side) -> CGFloat {
        switch side {
        case .below, .above: wide
        case .right, .left, .overSidebar: narrow
        }
    }

    static func fit(
        settings: CGRect,
        screen: CGRect,
        besideFirst: Bool = false,
        height: (CGFloat) -> CGFloat,
        tallest: ((CGFloat) -> CGFloat)? = nil
    ) -> Self {
        let long = CGSize(width: wide, height: height(wide))
        let tall = CGSize(width: narrow, height: height(narrow))
        let content = settings.minX + min(sidebarWidth, settings.width / 3)
        let x = clamp(
            content + (settings.maxX - content - long.width) / 2,
            screen.minX,
            screen.maxX - long.width
        )
        let under = CGPoint(x: x, y: settings.minY - gap - long.height)
        let y = clamp(settings.maxY - tall.height - 60, screen.minY, screen.maxY - tall.height)
        var options: [(Side, CGRect)] = [
            (.below, CGRect(origin: under, size: long)),
            (.right, CGRect(origin: CGPoint(x: settings.maxX + gap, y: y), size: tall)),
            (.left, CGRect(origin: CGPoint(x: settings.minX - gap - tall.width, y: y), size: tall)),
            (.above, CGRect(origin: CGPoint(x: x, y: settings.maxY + gap), size: long)),
        ]
        if besideFirst { options.append(options.removeFirst()) }
        let tallestLong = max(long.height, tallest?(wide) ?? 0)
        let fits = { (side: Side, frame: CGRect) -> Bool in
            let extra = tallestLong - long.height
            let whole = CGRect(
                x: frame.minX,
                y: side == .above ? frame.minY : frame.minY - extra,
                width: frame.width,
                height: frame.height + extra
            )
            return screen.contains(side == .below || side == .above ? whole : frame)
        }
        if let (side, frame) = options.first(where: fits) {
            return Self(side: side, frame: frame)
        }
        let corner = CGPoint(
            x: clamp(content - tall.width - 4, screen.minX, screen.maxX - tall.width),
            y: max(settings.minY, screen.minY) + 8
        )
        return Self(side: .overSidebar, frame: CGRect(origin: corner, size: tall))
    }

    private static func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
        max(low, min(value, max(low, high)))
    }
}
