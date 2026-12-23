import AppKit

setvbuf(stdout, nil, _IOLBF, 0)
guard ProcessInfo.processInfo.environment["RECALL_CLOUD_JOB"] == "1" else {
    print("Only for cloud Macs. Nothing was opened.")
    exit(3)
}
let zero = Double(CommandLine.arguments[1])!

@MainActor final class Marks: NSObject, NSApplicationDelegate {
    let label = NSTextView(frame: NSRect(x: 0, y: 0, width: 700, height: 380))
    var window: NSWindow?
    var shown = -1

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(
            contentRect: NSRect(x: 150, y: 150, width: 700, height: 380),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.title = "Made-up marks"
        label.font = .systemFont(ofSize: 60)
        label.isEditable = false
        window.contentView = label
        window.makeKeyAndOrderFront(nil)
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in
            MainActor.assumeIsolated { self.step() }
        }
        step()
    }

    func step() {
        let number = Int(Date().timeIntervalSince1970 - zero)
        guard number != shown else { return }
        shown = number
        label.string = "Screen mark \(number)\nThe lamp keeper counts to \(number) and writes it down."
        label.backgroundColor = number.isMultiple(of: 2) ? .white : .systemYellow
        if number == 2 || number == 30 { print("MARKS front \(NSApp.isActive)") }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let marks = MainActor.assumeIsolated { Marks() }
app.delegate = marks
app.run()
