import AppKit

final class Fill: NSView {
    let color: NSColor
    init(_ color: NSColor, _ size: NSSize) {
        self.color = color
        super.init(frame: NSRect(origin: .zero, size: size))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { frame.size }
    override func draw(_ rect: NSRect) {
        color.setFill()
        bounds.fill()
    }
}

@MainActor final class Maker {
    let words = CommandLine.arguments
    let x: CGFloat
    let color: NSColor
    let base: NSColor
    var home: NSWindow!
    var second: NSWindow?
    var popover: NSPopover?

    init() {
        x = CGFloat(Double(words[1])!)
        let green = words[2] == "green"
        color = green ? .init(srgbRed: 0, green: 1, blue: 0, alpha: 1) : .init(srgbRed: 1, green: 0, blue: 1, alpha: 1)
        base = green ? .init(srgbRed: 1, green: 0.5, blue: 0, alpha: 1) : .init(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        home = window(NSRect(x: x, y: 420, width: 300, height: 220), base)
    }

    func window(_ frame: NSRect, _ color: NSColor) -> NSWindow {
        let made = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        made.isReleasedWhenClosed = false
        made.contentView = Fill(color, frame.size)
        made.orderFrontRegardless()
        return made
    }

    func later(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated(work) }
        for mode in [RunLoop.Mode.common, .eventTracking, .modalPanel] { RunLoop.main.add(timer, forMode: mode) }
    }

    func open(_ kind: String, _ seconds: Double) {
        let place = NSRect(x: x + 60, y: 220, width: 180, height: 120)
        switch kind {
        case "separate":
            let made = window(place, color)
            later(seconds) { made.close() }
        case "child":
            let made = NSWindow(contentRect: place, styleMask: [.borderless], backing: .buffered, defer: false)
            made.isReleasedWhenClosed = false
            made.contentView = Fill(color, place.size)
            home.addChildWindow(made, ordered: .above)
            made.orderFrontRegardless()
            later(seconds) { [home] in
                home?.removeChildWindow(made)
                made.close()
            }
        case "sheet":
            let made = NSWindow(contentRect: place, styleMask: [.titled], backing: .buffered, defer: false)
            made.isReleasedWhenClosed = false
            made.contentView = Fill(color, place.size)
            home.beginSheet(made)
            later(seconds) { [home] in home?.endSheet(made) }
        case "popover":
            let made = NSPopover()
            let holder = NSViewController()
            holder.view = Fill(color, place.size)
            made.contentViewController = holder
            made.contentSize = place.size
            made.behavior = .applicationDefined
            made.animates = false
            made.show(relativeTo: NSRect(x: 100, y: 0, width: 40, height: 10), of: home.contentView!, preferredEdge: .minY)
            popover = made
            later(seconds) { made.close() }
        case "menu":
            let menu = NSMenu()
            let item = NSMenuItem()
            item.view = Fill(color, place.size)
            menu.addItem(item)
            later(seconds) { menu.cancelTracking() }
            menu.popUp(positioning: nil, at: NSPoint(x: place.minX, y: place.maxY), in: nil)
        case "second":
            second = window(NSRect(x: x, y: 60, width: 200, height: 100), .init(srgbRed: 0, green: 1, blue: 1, alpha: 1))
        case "gone":
            second?.close()
            second = nil
        default: break
        }
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let maker = MainActor.assumeIsolated { Maker() }
print("READY \(ProcessInfo.processInfo.processIdentifier) \(MainActor.assumeIsolated { maker.home.windowNumber })")
Thread.detachNewThread {
    while let line = readLine() {
        let words = line.split(separator: " ").map(String.init)
        guard words.count == 2, let seconds = Double(words[1]) else { continue }
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
            MainActor.assumeIsolated {
                maker.open(words[0], seconds)
                if words[0] == "second" { print("SECOND \(maker.second!.windowNumber)") }
            }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
    exit(0)
}
app.run()
