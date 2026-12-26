import AppKit
import SwiftUI
final class ActiveWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    @objc(_hasActiveAppearance) func hasActiveAppearance() -> Bool { true }
    @objc(hasKeyAppearance) func hasKeyAppearance() -> Bool { true }
    @objc(hasMainAppearance) func hasMainAppearance() -> Bool { true }
}

final class SelectedRow: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.unemphasizedSelectedContentBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }
}

@MainActor
func drawSelectedRows(in view: NSView) {
    for part in view.subviews {
        if let effect = part as? NSVisualEffectView, effect.material == .selection {
            guard !effect.isHidden else { continue }
            let row = SelectedRow(frame: effect.frame)
            view.addSubview(row, positioned: .below, relativeTo: effect)
            effect.isHidden = true
        } else {
            drawSelectedRows(in: part)
        }
    }
}


struct Own: ButtonStyle { func makeBody(configuration: Configuration) -> some View { configuration.label.padding(4).border(.black) } }
struct F: View {
    var dark: Bool
    var inner: Bool
    @State var on = true
    var body: some View {
        let t = dark ? Color(red: 0.97, green: 0.98, blue: 0.99) : Color(red: 0.08, green: 0.13, blue: 0.18)
        let s = dark ? Color(red: 0.89, green: 0.91, blue: 0.95) : Color(red: 0.2, green: 0.25, blue: 0.35)
        let c = dark ? Color(red: 0.35, green: 0.65, blue: 0.96) : Color(red: 0.06, green: 0.32, blue: 0.22)
        Form {
            Section {
                Picker("Seg", selection: $on) { Text("Single Tap").tag(true); Text("Double").tag(false) }.pickerStyle(.segmented).tint(inner ? t : c)
                Picker("Seg off", selection: $on) { Text("Single Tap").tag(true); Text("Double").tag(false) }.pickerStyle(.segmented).tint(inner ? t : c).disabled(true)
                Picker("Radio", selection: $on) { Text("Ask").tag(true); Text("Never").tag(false) }.pickerStyle(.radioGroup).tint(inner ? t : c)
                Picker("Menu", selection: $on) { Text("Ask").tag(true); Text("Never").tag(false) }.tint(inner ? t : c)
            } header: { Text("Head") } footer: { Text("Footer") }
        }
        .formStyle(.grouped).scrollContentBackground(.hidden)
        .foregroundStyle(t, s, t.opacity(0.2)).tint(dark ? .blue : .brown)
        .buttonStyle(Own())
        .environment(\.colorScheme, dark ? .dark : .light)
        .background(dark ? Color(red: 0.05, green: 0.25, blue: 0.55) : Color(red: 0.6, green: 0.9, blue: 0.82))
    }
}
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
for (n, d, i) in [(0, false, false), (1, false, true), (2, true, false), (3, true, true)] {
    let host = NSHostingView(rootView: F(dark: d, inner: i))
    host.frame = NSRect(x: 0, y: 0, width: 420, height: 440)
    let w = ActiveWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false; w.appearance = NSAppearance(named: d ? .darkAqua : .aqua); w.contentView = host
    for _ in 0..<15 { host.layoutSubtreeIfNeeded(); try! await Task.sleep(for: .milliseconds(20)) }
    let map = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 840, pixelsHigh: 880, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    map.size = host.bounds.size; host.cacheDisplay(in: host.bounds, to: map)
    try! map.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(["light-accent", "light-text", "dark-accent", "dark-text"][n] + ".png"))
}
