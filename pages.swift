import AppKit
import ApplicationServices

setvbuf(stdout, nil, _IOLBF, 0)
guard ProcessInfo.processInfo.environment["RECALL_CLOUD_JOB"] == "1" else { print("Only for cloud Macs."); exit(3) }
let args = CommandLine.arguments

func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var found: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &found) == .success ? found : nil
}

func plain(_ text: String) -> String { String(decoding: Data(base64Encoded: text) ?? Data(), as: UTF8.self) }

final class Pages: NSObject, NSApplicationDelegate {
    var window: NSWindow?
    var view: NSTextView?
    var step = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 760, height: 560), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Notes"
        let scroll = NSTextView.scrollableTextView()
        view = scroll.documentView as? NSTextView
        view?.isEditable = false
        view?.font = NSFont.systemFont(ofSize: 16)
        window.contentView = scroll
        self.window = window
        front()
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in MainActor.assumeIsolated { self.move() } }
        Thread.detachNewThread {
            while let line = readLine() { DispatchQueue.main.async { self.take(line) } }
            exit(0)
        }
        print("READY")
    }

    func front() {
        window?.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    func move() {
        step += 1
        let point = CGPoint(x: 300 + step % 2 * 3, y: 300)
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    func take(_ line: String) {
        let part = line.split(separator: " ").map(String.init)
        guard part.count >= 3 else { return }
        if part[0] == "show", part.count == 4 {
            window?.title = plain(part[2])
            view?.string = plain(part[3])
            if !NSApplication.shared.isActive { front() }
        }
        if part[0] == "add", let view { view.string += "\n" + plain(part[2]) }
        print("SHOWN \(part[1]) \(String(format: "%.3f", Date().timeIntervalSince1970)) \(NSApplication.shared.isActive ? 1 : 0)")
    }
}

switch args.count > 1 ? args[1] : "" {
case "access":
    print("ACCESS accessibility \(AXIsProcessTrusted()) screen \(CGPreflightScreenCaptureAccess())")
case "press":
    let app = AXUIElementCreateApplication(Int32(args[2]) ?? 0)
    var queue = value(app, "AXWindows") as? [AXUIElement] ?? []
    var index = 0
    while index < queue.count, index < 1500 {
        let item = queue[index]
        if value(item, "AXRole") as? String == "AXButton", ["AXTitle", "AXDescription"].contains(where: { value(item, $0) as? String == args[3] }) {
            print("PRESSED \(args[3]) \(AXUIElementPerformAction(item, "AXPress" as CFString).rawValue)")
            exit(0)
        }
        queue += value(item, "AXChildren") as? [AXUIElement] ?? []
        index += 1
    }
    print("NO BUTTON \(args[3]), looked at \(queue.count) items")
default:
    let app = NSApplication.shared
    let pages = MainActor.assumeIsolated { Pages() }
    app.delegate = pages
    app.setActivationPolicy(.regular)
    withExtendedLifetime(pages) { app.run() }
}
