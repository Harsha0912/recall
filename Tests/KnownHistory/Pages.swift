import AppKit

struct Page: Codable, Equatable {
    var title: String
    var text: String
    var red: Double
    var green: Double
    var blue: Double
}

let source = URL(
    fileURLWithPath: Bundle.main.object(forInfoDictionaryKey: "StageFile") as! String
)
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(
    contentRect: NSRect(x: 60, y: 60, width: 900, height: 600),
    styleMask: [.titled],
    backing: .buffered,
    defer: false
)
let scroll = NSTextView.scrollableTextView()
scroll.hasVerticalScroller = false
let text = scroll.documentView as! NSTextView
text.isEditable = false
text.font = .systemFont(ofSize: 15)
text.layoutManager?.allowsNonContiguousLayout = false
let panel = NSView(frame: .zero)
panel.wantsLayer = true
let bar = CALayer()
bar.backgroundColor = NSColor.white.cgColor
bar.frame = NSRect(x: 20, y: 20, width: 30, height: 60)
panel.layer?.addSublayer(bar)
var steps = 0
Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
    steps += 1
    bar.frame.origin.x = CGFloat(20 + steps % 10 * 35)
}
let stack = NSStackView(views: [scroll, panel])
stack.orientation = .horizontal
stack.distribution = .fillEqually
window.contentView = stack
var shown: Page?
Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
    guard let data = try? Data(contentsOf: source),
        let page = try? JSONDecoder().decode(Page.self, from: data), page != shown
    else { return }
    if let before = shown, before.title == page.title, page.text.hasPrefix(before.text) {
        text.textStorage?.append(
            NSAttributedString(
                string: String(page.text.dropFirst(before.text.count)),
                attributes: [.font: NSFont.systemFont(ofSize: 15)]
            )
        )
    } else {
        text.string = page.text
    }
    shown = page
    window.title = page.title
    panel.layer?.backgroundColor = NSColor(
        srgbRed: page.red,
        green: page.green,
        blue: page.blue,
        alpha: 1
    ).cgColor
    text.scrollToEndOfDocument(nil)
}
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
app.run()
