import AppKit

final class Delegate: NSObject, NSApplicationDelegate {
    let window = NSWindow(
        contentRect: NSRect(x: 60, y: 160, width: 640, height: 320),
        styleMask: [.titled], backing: .buffered, defer: false)
    let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
    var shown = ""

    func applicationDidFinishLaunching(_ notification: Notification) {
        let path = "/private/tmp/from-preview/\(Bundle.main.bundleIdentifier ?? "none").txt"
        view.font = .systemFont(ofSize: 30)
        window.contentView = view
        window.title = "Sample"
        window.makeKeyAndOrderFront(nil)
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
            guard text != self.shown else { return }
            self.shown = text
            self.view.string = text
            self.window.title = "Sample \(text.split(separator: " ").first ?? "")"
        }
    }
}

let app = NSApplication.shared
let delegate = Delegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
