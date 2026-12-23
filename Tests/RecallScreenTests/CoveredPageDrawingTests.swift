import AppKit
import SwiftUI
import Testing

private let marker = Color(red: 1, green: 0, blue: 1)

private struct MarkedList: NSViewRepresentable {
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 160))
        let rows = NSHostingView(rootView: marker.frame(height: 80))
        rows.frame = NSRect(x: 0, y: 0, width: 300, height: 120)
        scroll.documentView = rows
        scroll.drawsBackground = false
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {}
}

private struct Panel: View {
    var covered: Bool

    var body: some View {
        ZStack {
            VStack {
                Text("Covered").font(.largeTitle).foregroundStyle(marker)
                MarkedList()
            }
            .opacity(covered ? 0 : 1)
            if covered {
                VStack(spacing: 0) {
                    Color(red: 0, green: 1, blue: 0).frame(height: 40)
                    Spacer()
                }
            }
        }
        .frame(width: 300, height: 240)
        .background { Rectangle().fill(.regularMaterial) }
    }
}

private struct Seen {
    var marker = 0
    var page = 0
}

@MainActor
private func drawn(covered: Bool, dark: Bool) throws -> Seen {
    let view = NSHostingView(rootView: Panel(covered: covered))
    view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    view.wantsLayer = true
    view.frame = NSRect(x: 0, y: 0, width: 300, height: 240)
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
    CATransaction.flush()
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let image = try #require(bitmap.cgImage)
    let (width, height) = (image.width, image.height)
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let context = CGContext(
        data: &bytes,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )
    context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    var seen = Seen()
    for start in stride(from: 0, to: bytes.count, by: 4) {
        let (red, green, blue) = (bytes[start], bytes[start + 1], bytes[start + 2])
        if red > 170, green < 90, blue > 170 { seen.marker += 1 }
        if red < 130, green > 170, blue < 130 { seen.page += 1 }
    }
    return seen
}

@MainActor
@Test(arguments: [false, true])
func macOSLeavesACoveredPageOutOfADrawnView(dark: Bool) throws {
    let open = try drawn(covered: false, dark: dark)
    #expect(open.marker > 2_000 && open.page == 0)
    let covered = try drawn(covered: true, dark: dark)
    #expect(covered.marker == 0 && covered.page > 2_000)
}
