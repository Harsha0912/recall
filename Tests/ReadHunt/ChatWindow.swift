import AppKit

@MainActor
final class ChatWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = ChatWindow()
    let lines = (0..<6_000).map { row in
        if row == 0 { return "zinniatop first message" }
        if row == 5_999 { return "zinniabottom last message" }
        return row % 97 == 90 || row == 5_990
            ? "password: Blue!Tulip#48\(row)Xq7" : "\(row) garden plan and travel notes, made up"
    }

    func numberOfRows(in tableView: NSTableView) -> Int { lines.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        NSTextField(labelWithString: lines[row])
    }

    static func run() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let window = NSWindow(
            contentRect: NSRect(x: 60, y: 80, width: 860, height: 600),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = "Chat"
        let scroll = NSScrollView(frame: window.contentView?.bounds ?? .zero)
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        let table = NSTableView(frame: scroll.bounds)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("text"))
        column.width = 820
        table.addTableColumn(column)
        table.dataSource = shared
        table.delegate = shared
        scroll.documentView = table
        window.contentView?.addSubview(scroll)
        table.reloadData()
        app.finishLaunching()
        app.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        table.scrollRowToVisible(shared.lines.count - 1)
        app.run()
        exit(0)
    }
}
