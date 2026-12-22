import AppKit

let folder = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : Bundle.main.object(forInfoDictionaryKey: "StageFile") as! String
let secret = Bundle.main.bundleIdentifier?.hasSuffix("secret") == true
let words = "plan budget river window market garden letter music train winter report coffee bridge summer paper".split(separator: " ")
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 1000, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
window.title = secret ? "Made up bank" : "Made up notes"
let scroll = NSTextView.scrollableTextView()
scroll.hasVerticalScroller = false
let text = scroll.documentView as! NSTextView
text.isEditable = false
text.isSelectable = false
text.font = .systemFont(ofSize: 15)
let video = NSView(frame: .zero)
video.wantsLayer = true
video.layer?.backgroundColor = NSColor.systemTeal.cgColor
let stack = NSStackView(views: [scroll, video])
stack.orientation = .horizontal
stack.distribution = .fillEqually
window.contentView = stack
var ticks = 0
func add(_ count: Int = 1, follow: Bool) {
    for _ in 0..<count {
        let line = (0..<9).map { _ in String(words.randomElement()!) }.joined(separator: " ")
        text.textStorage?.append(NSAttributedString(string: "\(Int.random(in: 100...999)) \(line)\n", attributes: [.font: NSFont.systemFont(ofSize: 15)]))
    }
    if text.string.count > 9000, follow { text.string = String(text.string.suffix(3000)) }
    if follow { text.scrollToEndOfDocument(nil) } else { text.scroll(.zero) }
}
add(12, follow: true)
var before = ""
Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
    ticks += 1
    let mode = (try? String(contentsOfFile: folder, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "still"
    if mode != before {
        before = mode
        if mode == "hidden" { text.string = ""; add(80, follow: false) }
    }
    switch mode {
    case "work" where (ticks / 900) % 2 == 0 && ticks % 40 == 0: add(follow: true)
    case "busy" where ticks % 40 == 0: add(follow: true)
    case "hidden" where ticks % 50 == 0: add(follow: false)
    case "video":
        video.layer?.backgroundColor = NSColor(hue: CGFloat(ticks % 50) / 50, saturation: 0.7, brightness: 0.8, alpha: 1).cgColor
    default: break
    }
}
window.makeKeyAndOrderFront(nil)
app.run()
