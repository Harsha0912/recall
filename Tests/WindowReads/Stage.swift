import AppKit
import Foundation

struct Words {
    var state: UInt64 = 5
    static let list = [
        "the", "and", "review", "budget", "meeting", "notes", "quarter", "plan", "draft", "update",
        "status", "ticket", "invoice", "design", "chart", "report", "launch", "week", "travel",
    ]

    mutating func number(_ below: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((state >> 33) % UInt64(below))
    }

    mutating func sentence(_ count: Int) -> String {
        var words: [String] = []
        for _ in 0..<count { words.append(Self.list[number(Self.list.count)] + String(number(90))) }
        return words.joined(separator: " ")
    }
}

@MainActor
final class Rows: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var lines: [String] = []

    func numberOfRows(in tableView: NSTableView) -> Int { lines.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("line")
        if let old = tableView.makeView(withIdentifier: id, owner: nil) as? NSTextField {
            old.stringValue = lines[row]
            return old
        }
        let field = NSTextField(labelWithString: lines[row])
        field.identifier = id
        return field
    }
}

@MainActor
enum Stage {
    static var words = Words()
    static var windows: [NSWindow] = []
    static var editor: NSTextView?
    static var field: NSTextField?
    static var table: NSTableView?
    static let rows = Rows()
    static var step = 0
    static var lastBeat = ContinuousClock.now
    static var late = 0.0
    static var longest = 0.0
    static var lastFront = -1

    static func window(_ index: Int, title: String) -> NSWindow {
        let place = NSRect(
            x: 30 + index * 13 % 300,
            y: 50 + index * 7 % 120,
            width: 860,
            height: 600
        )
        let window = NSWindow(
            contentRect: place,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = title
        windows.append(window)
        return window
    }

    static func simple(_ index: Int) {
        let window = window(index, title: "Form \(index)")
        for line in 0..<12 {
            let label = NSTextField(labelWithString: words.sentence(6))
            label.frame = NSRect(x: 20, y: 60 + line * 30, width: 700, height: 22)
            window.contentView?.addSubview(label)
        }
        let entry = NSTextField(string: "Draft")
        entry.frame = NSRect(x: 20, y: 20, width: 700, height: 24)
        window.contentView?.addSubview(entry)
        field = entry
        window.orderFront(nil)
    }

    static func text(lines: Int, perLine: Int, title: String) {
        let window = window(0, title: title)
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = window.contentView?.bounds ?? .zero
        scroll.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(scroll)
        let view = scroll.documentView as? NSTextView
        var all: [String] = []
        for _ in 0..<lines { all.append(words.sentence(perLine)) }
        all[0] = "FIRSTMARK"
        all[all.count - 1] = "LASTMARK"
        view?.string = all.joined(separator: "\n")
        editor = view
        window.orderFront(nil)
    }

    static func chat() {
        for _ in 0..<3_000 { rows.lines.append(words.sentence(9)) }
        rows.lines[0] = "FIRSTMARK"
        rows.lines[2_999] = "LASTMARK"
        let window = window(0, title: "Chat")
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 40, width: 860, height: 560))
        let view = NSTableView(frame: scroll.bounds)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("text"))
        column.width = 820
        view.addTableColumn(column)
        view.dataSource = rows
        view.delegate = rows
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        window.contentView?.addSubview(scroll)
        let entry = NSTextField(string: "")
        entry.frame = NSRect(x: 10, y: 8, width: 800, height: 24)
        window.contentView?.addSubview(entry)
        field = entry
        table = view
        view.reloadData()
        view.scrollRowToVisible(2_999)
        window.orderFront(nil)
    }

    static func act(_ scene: String, _ action: String) {
        step += 1
        if action == "typing" {
            let word = words.sentence(1) + " "
            if let editor {
                let place = scene == "terminal" ? editor.textStorage?.length ?? 0 : 200
                editor.textStorage?.insert(NSAttributedString(string: word), at: place)
            } else if let field {
                field.stringValue = String((field.stringValue + word).suffix(80))
            }
        }
        guard action == "scroll" else { return }
        if let editor {
            if scene == "terminal" {
                let line = NSAttributedString(string: "\n" + words.sentence(9))
                editor.textStorage?.append(line)
                editor.scrollToEndOfDocument(nil)
            } else {
                editor.scroll(NSPoint(x: 0, y: (step * 90) % 9_000))
            }
        } else if let table {
            table.scrollRowToVisible((step * 6) % 2_900)
        } else if let window = windows.last {
            window.setFrameOrigin(NSPoint(x: 40 + step % 60, y: 60))
        }
    }

    static func beat() {
        let now = ContinuousClock.now
        let gap = (now - lastBeat) / .milliseconds(1)
        lastBeat = now
        longest = max(longest, gap - 4)
        if gap > 33 { late += gap - 4 }
    }

    static func run(_ scene: String, _ action: String, log: String, turn: Int) {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        switch scene {
        case "document": text(lines: 3_000, perLine: 12, title: "Long document")
        case "page": text(lines: 60, perLine: 12, title: "Short document")
        case "terminal": text(lines: 10_000, perLine: 9, title: "Terminal")
        case "chat": chat()
        case "windows": for index in 0..<40 { simple(index) }
        default: simple(0)
        }
        FileManager.default.createFile(atPath: log, contents: nil)
        let output = FileHandle(forWritingAtPath: log)
        let work = Timer(timeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { act(scene, action) }
        }
        let pulse = Timer(timeInterval: 0.004, repeats: true) { _ in
            MainActor.assumeIsolated { beat() }
        }
        let report = Timer(timeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                let second = Date().timeIntervalSince1970
                let line = "\(second) \(late) \(longest)\n"
                output?.write(Data(line.utf8))
                late = 0
                longest = 0
                guard turn >= 0 else { return }
                let front = Int(second / 8) % 2
                if front == turn, lastFront != front {
                    NSApplication.shared.activate(ignoringOtherApps: true)
                    windows.last?.makeKeyAndOrderFront(nil)
                }
                lastFront = front
            }
        }
        for timer in [work, pulse, report] { RunLoop.main.add(timer, forMode: .common) }
        if action == "end" { editor?.scrollToEndOfDocument(nil) }
        app.finishLaunching()
        app.activate(ignoringOtherApps: true)
        windows.last?.makeKeyAndOrderFront(nil)
        app.run()
    }
}
