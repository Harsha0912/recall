import AppKit
import SwiftUI

let red = Color(.sRGB, red: 1, green: 0, blue: 0)
var painted: AttributedString {
    var text = AttributedString("Hint C")
    text.foregroundColor = red
    return text
}
var native: AttributedString {
    var text = AttributedString("Hint D")
    text.appKit.foregroundColor = .red
    return text
}

struct Fields: View {
    @State var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Hint 0", text: $text)
            TextField("Hint A", text: $text, prompt: Text("Hint A").foregroundStyle(red))
            TextField("Hint B", text: $text, prompt: Text("Hint B").foregroundColor(red))
            TextField("Hint C", text: $text, prompt: Text(painted))
            TextField("Hint D", text: $text, prompt: Text(native))
            TextField("Hint E", text: $text).foregroundStyle(red)
            TextField("Hint F", text: $text, prompt: Text("Hint F").foregroundStyle(red)).foregroundStyle(red)
            TextField("Hint G", text: $text, prompt: Text("Hint G").foregroundStyle(red), axis: .vertical)
            TextField("Hint H", text: $text)
        }
        .font(.system(size: 23))
        .textFieldStyle(.plain)
        .padding()
        .frame(width: 300, height: 380, alignment: .topLeading)
        .background(.white)
    }
}

@MainActor func fields(_ view: NSView) -> [NSTextField] {
    (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields)
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let host = NSHostingView(rootView: Fields())
host.frame = NSRect(x: 0, y: 0, width: 300, height: 380)
let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
window.isReleasedWhenClosed = false
window.appearance = NSAppearance(named: .aqua)
window.contentView = host
for _ in 0..<15 { host.layoutSubtreeIfNeeded(); try! await Task.sleep(for: .milliseconds(20)) }
for field in fields(host) {
    print(type(of: field), field.placeholderString ?? "none", field.placeholderAttributedString.map { "\($0)" } ?? "no attributes")
}
if let last = fields(host).last {
    last.placeholderAttributedString = NSAttributedString(string: "Hint H", attributes: [.foregroundColor: NSColor.red, .font: NSFont.systemFont(ofSize: 23)])
}
@MainActor func picture(_ name: String) -> NSBitmapImageRep {
    let map = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 760, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    map.size = host.bounds.size
    host.cacheDisplay(in: host.bounds, to: map)
    try! map.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name + ".png"))
    return map
}
@MainActor func red(_ map: NSBitmapImageRep, _ field: NSTextField) -> Int {
    let place = field.convert(field.bounds, to: host)
    let top = host.isFlipped ? place.minY : host.bounds.height - place.maxY
    var count = 0
    for y in Int(top * 2)..<min(760, Int((top + place.height) * 2)) {
        for x in 0..<600 {
            var part = [Int](repeating: 0, count: 5)
            map.getPixel(&part, atX: x, y: y)
            if part[0] > 180, part[1] < 90, part[2] < 90 { count += 1 }
        }
    }
    return count
}
let quiet = picture("not-focused")
let all = fields(host)
for (index, field) in all.enumerated() {
    let taken = window.makeFirstResponder(field)
    for _ in 0..<15 { host.layoutSubtreeIfNeeded(); try! await Task.sleep(for: .milliseconds(20)) }
    let name = "0ABCDEFGH".map(String.init)[index]
    print("Hint \(name): focus \(taken), red points without focus \(red(quiet, field)), with focus \(red(picture("focused-" + name), field))")
}
