import SwiftUI

extension SharePart {
    var label: String {
        let cut = region.pixels
        let place =
            "Part of Display \(outgoing.displayID), \(cut.width) × \(cut.height) px "
            + "at \(cut.left), \(cut.top) of \(region.frameWidth) × \(region.frameHeight)"
        let size = isNative ? "" : ", sent scaled to \(outgoing.width) × \(outgoing.height) px"
        return place + size
            + ". Its position and size on the screen, and the screen size, are also sent."
    }

    func outline(in size: CGSize) -> CGRect {
        let scale = min(size.width / CGFloat(context.width), size.height / CGFloat(context.height))
        let drawn = CGSize(
            width: CGFloat(context.width) * scale,
            height: CGFloat(context.height) * scale
        )
        let origin = CGPoint(x: (size.width - drawn.width) / 2, y: (size.height - drawn.height) / 2)
        let unit = region.unit
        return CGRect(
            x: origin.x + unit.minX * drawn.width,
            y: origin.y + unit.minY * drawn.height,
            width: unit.width * drawn.width,
            height: unit.height * drawn.height
        )
    }
}

@MainActor
struct SharePartView: View {
    static let outlineColor = Color(red: 1, green: 0.6, blue: 0)
    static let corner: CGFloat = 12
    static let inset = (corner * (1 - 0.5.squareRoot())).rounded(.up)

    let part: SharePart
    let height: CGFloat

    var body: some View {
        let time = part.outgoing.capturedAt.formatted(.dateTime.hour().minute().second())
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                panel(
                    "Will be shared",
                    label: "Will be shared: part of the screen at \(time), "
                        + "\(part.outgoing.width) by \(part.outgoing.height) pixels",
                    identifier: "recall.share.outgoing"
                ) {
                    Image(decorative: part.outgoing.image, scale: 1).resizable().scaledToFit()
                }
                panel(
                    "Only on this Mac, not shared",
                    label: "Only on this Mac, not shared: whole screen at \(time) "
                        + "with the shared part outlined",
                    identifier: "recall.share.context"
                ) {
                    Image(decorative: part.context.image, scale: 1).resizable().scaledToFit()
                        .overlay {
                            GeometryReader { space in
                                Path(part.outline(in: space.size))
                                    .stroke(Self.outlineColor, lineWidth: 2)
                            }
                        }
                }
            }
            Text(part.label)
                .font(.callout.monospacedDigit())
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("recall.share.part")
        }
    }

    private func panel(
        _ title: String,
        label: String,
        identifier: String,
        @ViewBuilder content: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            ZStack {
                RoundedRectangle(cornerRadius: Self.corner, style: .circular)
                    .fill(.black.opacity(0.08))
                content().padding(Self.inset)
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: Self.corner, style: .circular))
            .overlay(
                RoundedRectangle(cornerRadius: Self.corner, style: .circular)
                    .strokeBorder(.primary.opacity(0.06))
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityIdentifier(identifier)
        }
    }
}
