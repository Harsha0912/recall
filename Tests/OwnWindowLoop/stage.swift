import AppKit

guard ProcessInfo.processInfo.environment["RECALL_CLOUD_JOB"] == "1" else {
    print("Only for cloud Macs. Nothing was opened.")
    exit(3)
}

@MainActor
final class Stage: NSObject, NSApplicationDelegate {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1100, height: 660),
        styleMask: [.titled, .closable, .resizable],
        backing: .buffered,
        defer: false
    )
    let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 1100, height: 660))

    func applicationDidFinishLaunching(_ notification: Notification) {
        text.isEditable = false
        text.font = .systemFont(ofSize: 22)
        text.textColor = .black
        text.autoresizingMask = [.width, .height]
        text.textContainerInset = NSSize(width: 30, height: 30)
        window.contentView = text
        window.isReleasedWhenClosed = false
        window.center()
        Thread.detachNewThread {
            while let line = readLine() {
                DispatchQueue.main.async { MainActor.assumeIsolated { self.show(line) } }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        }
        print("READY")
        fflush(stdout)
    }

    func show(_ line: String) {
        let parts = line.components(separatedBy: "|")
        if parts[0] == "page", parts.count > 3 {
            window.title = parts[1]
            let value = Int(parts[2], radix: 16) ?? 0xFFFFFF
            text.backgroundColor = NSColor(
                srgbRed: Double(value >> 16) / 255,
                green: Double(value >> 8 & 255) / 255,
                blue: Double(value & 255) / 255,
                alpha: 1
            )
            text.string = parts[3...].joined(separator: "\n")
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        print("SHOWN \(window.windowNumber)")
        fflush(stdout)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let stage = Stage()
    app.setActivationPolicy(.regular)
    app.delegate = stage
    withExtendedLifetime(stage) { app.run() }
}
