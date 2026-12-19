import AppKit
import CoreGraphics
import Darwin
import ImageIO

private enum Failure: Error {
    case invalid
}

private struct Panel {
    static let columns = 24
    static let rows = 12
    let cells: [UInt8]

    init(_ token: String) throws {
        guard token.utf8.count == 16,
            token.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
            let bits = UInt64(token, radix: 16)
        else { throw Failure.invalid }
        var pixels = [UInt8](repeating: 0, count: Self.columns * Self.rows)
        for bit in 0..<64 {
            let offset = (2 + bit / 8) * Self.columns + 4 + 2 * (bit % 8)
            pixels[offset + Int((bits >> bit) & 1)] = 255
        }
        cells = pixels
    }

    func draw(in context: CGContext, bounds: CGRect) {
        context.setShouldAntialias(false)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(bounds)
        context.setFillColor(gray: 1, alpha: 1)
        let width = bounds.width / CGFloat(Self.columns)
        let height = bounds.height / CGFloat(Self.rows)
        for index in cells.indices where cells[index] == 255 {
            let x = CGFloat(index % Self.columns) * width
            let y = CGFloat(Self.rows - 1 - index / Self.columns) * height
            context.fill(CGRect(x: x, y: y, width: width, height: height))
        }
    }

    func matches(_ image: CGImage) throws -> Bool {
        let width = Self.columns * 8
        let height = Self.rows * 8
        let context = try bitmap(width, height)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else {
            throw Failure.invalid
        }
        for row in 0..<Self.rows {
            for column in 0..<Self.columns {
                if row >= 10 && (2..<22).contains(column) { continue }
                var sum = 0
                for y in 2...5 {
                    let start = (row * 8 + y) * context.bytesPerRow + column * 8
                    for x in 2...5 { sum += Int(pixels[start + x]) }
                }
                let expected = Int(cells[row * Self.columns + column])
                if abs(sum / 16 - expected) > 75 { return false }
            }
        }
        return true
    }
}

private func bitmap(_ width: Int, _ height: Int) throws -> CGContext {
    guard
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        )
    else { throw Failure.invalid }
    return context
}

private enum JPEG {
    static let byteLimit = 16 * 1024 * 1024

    static func validSize(_ width: Int, _ height: Int) -> Bool {
        (1...8192).contains(width) && (1...8192).contains(height) && width * height <= 32_000_000
    }

    static func encode(_ width: Int, _ height: Int, draw: (CGContext, CGRect) -> Void) throws
        -> Data
    {
        guard validSize(width, height), width >= 96, height >= 48 else { throw Failure.invalid }
        let context = try bitmap(width, height)
        draw(context, CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        guard let image = context.makeImage(),
            let writer = CGImageDestinationCreateWithData(
                data as CFMutableData,
                "public.jpeg" as CFString,
                1,
                nil
            )
        else { throw Failure.invalid }
        let options = [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary
        CGImageDestinationAddImage(writer, image, options)
        guard CGImageDestinationFinalize(writer) else { throw Failure.invalid }
        return data as Data
    }

    static func singleFrame(_ data: Data) -> Bool {
        guard data.starts(with: [0xFF, 0xD8]) else { return false }
        var cursor = 2
        var scanning = false
        while cursor < data.count {
            if scanning {
                guard let marker = data[cursor...].firstIndex(of: 0xFF) else { return false }
                cursor = marker
            }
            guard data[cursor] == 0xFF else { return false }
            while cursor < data.count && data[cursor] == 0xFF { cursor += 1 }
            guard cursor < data.count else { return false }
            let code = data[cursor]
            cursor += 1
            if code == 0xD9 { return scanning && cursor == data.count }
            if scanning && (code == 0 || (0xD0...0xD7).contains(code)) { continue }
            guard code != 0xD8, cursor + 2 <= data.count else { return false }
            let length = Int(data[cursor]) * 256 + Int(data[cursor + 1])
            guard length >= 2 else { return false }
            cursor += length
            scanning = code == 0xDA
        }
        return false
    }

    static func decode(_ data: Data) throws -> CGImage {
        guard data.count <= byteLimit, singleFrame(data),
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            CGImageSourceGetType(source) as String? == "public.jpeg",
            CGImageSourceGetCount(source) == 1,
            CGImageSourceGetStatus(source) == .statusComplete,
            let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = info[kCGImagePropertyPixelWidth] as? Int,
            let height = info[kCGImagePropertyPixelHeight] as? Int,
            validSize(width, height),
            let image = CGImageSourceCreateImageAtIndex(
                source,
                0,
                [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            ),
            image.width == width, image.height == height,
            CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { throw Failure.invalid }
        return image
    }

    static func read() throws -> CGImage {
        var data = Data()
        while let chunk = try FileHandle.standardInput.read(upToCount: 65536), !chunk.isEmpty {
            guard data.count + chunk.count <= byteLimit else { throw Failure.invalid }
            data.append(chunk)
        }
        return try decode(data)
    }

    static func check() throws -> Bool {
        let panel = try Panel("0123456789abcdef")
        let other = try Panel("0123456789abcdee")
        let data = try encode(960, 600, draw: panel.draw)
        let image = try decode(data)
        let resized = try encode(512, 320) { context, rect in
            context.interpolationQuality = .high
            context.draw(image, in: rect)
        }
        let covered = try encode(960, 600) { context, rect in
            panel.draw(in: context, bounds: rect)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 880, y: 535, width: 80, height: 65))
        }
        let blank = try encode(960, 600) { context, rect in
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(rect)
        }
        return try panel.matches(image) && !other.matches(image)
            && panel.matches(decode(resized)) && !panel.matches(decode(blank))
            && !panel.matches(decode(covered))
            && (try? decode(data.dropLast())) == nil && (try? decode(data + data)) == nil
    }
}

@MainActor
private final class PanelView: NSView {
    private(set) var drawn = false
    var panel: Panel? {
        didSet {
            drawn = false
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { exit(2) }
        guard let panel else { return }
        panel.draw(in: context, bounds: bounds)
        drawn = true
    }
}

@MainActor
private final class FixtureWindow: NSWindow {
    override var canBecomeKey: Bool { true }

    var onCancel: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?() }
    }
}

@MainActor
private final class Fixture: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let started = ContinuousClock.now
    private let display = CGMainDisplayID()
    private let window: FixtureWindow
    private let view: PanelView
    private let label = NSTextField(labelWithString: "")
    private var step = 0
    private var line = [UInt8]()
    private var pending: ContinuousClock.Instant?
    private var cancelling = false
    private var disconnected: ContinuousClock.Instant?

    init(screen: NSScreen) {
        window = FixtureWindow(
            contentRect: screen.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        view = PanelView(frame: NSRect(origin: .zero, size: screen.frame.size))
        super.init()
        window.delegate = self
        window.onCancel = { [weak self] in self?.cancel() }
        window.title = "Visual verification"
        window.isRestorable = false
        window.hasShadow = false
        window.animationBehavior = .none
        window.backgroundColor = .black
        window.contentView = view
        label.textColor = .white
        label.alignment = .center
        label.font = .systemFont(ofSize: 24)
        label.frame = NSRect(x: 0, y: view.bounds.height / 16, width: view.bounds.width, height: 36)
        view.addSubview(label)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(stop),
            name: NSWorkspace.screensDidSleepNotification,
            object: nil
        )
        let timer = Timer(
            timeInterval: 0.05,
            target: self,
            selector: #selector(tick),
            userInfo: nil,
            repeats: true
        )
        RunLoop.main.add(timer, forMode: .common)
    }

    private func cancel() {
        guard !cancelling else { return }
        cancelling = true
        label.stringValue = "Stopping the test. Please wait."
        try? FileHandle.standardOutput.write(contentsOf: Data("CANCEL\n".utf8))
    }

    @objc private func stop(_ notification: Notification) { cancel() }

    func applicationDidChangeScreenParameters(_ notification: Notification) { cancel() }

    func windowDidResignKey(_ notification: Notification) { cancel() }

    func applicationDidResignActive(_ notification: Notification) {
        if view.panel != nil { cancel() }
    }

    private var singleDisplay: Bool {
        var count: UInt32 = 0
        return CGGetOnlineDisplayList(0, nil, &count) == .success && count == 1
            && CGMainDisplayID() == display && CGDisplayIsAsleep(display) == 0
            && CGDisplayIsActive(display) != 0 && NSScreen.screens.count == 1
    }

    private func command() -> Panel? {
        var input = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        while poll(&input, 1, 0) > 0 {
            var byte: UInt8 = 0
            guard Darwin.read(STDIN_FILENO, &byte, 1) == 1 else {
                disconnected = .now
                cancel()
                return nil
            }
            if byte == 10 {
                defer { line.removeAll(keepingCapacity: true) }
                let text = String(decoding: line, as: UTF8.self)
                if text == "quit" { exit(0) }
                guard text.hasPrefix("show "), let panel = try? Panel(String(text.dropFirst(5)))
                else { exit(2) }
                return panel
            }
            guard (32...126).contains(byte), line.count < 21 else { exit(2) }
            line.append(byte)
        }
        return nil
    }

    @objc private func tick(_ timer: Timer) {
        let now = ContinuousClock.now
        let elapsed = started.duration(to: now)
        guard elapsed < .seconds(300) else { exit(2) }
        if let disconnected {
            if disconnected.duration(to: now) >= .seconds(45) { exit(2) }
            return
        }
        if !singleDisplay { cancel() }
        if cancelling {
            _ = command()
            return
        }
        let next = Int(elapsed.components.seconds) + 1
        if step != next {
            step = next
            let title = String(
                format: "Step %03d of the local screen test. Escape to cancel.",
                step
            )
            label.stringValue = title
            label.setAccessibilityLabel(title)
        }
        if view.panel != nil {
            let front =
                NSApp.isActive && window.isKeyWindow && window.isVisible && window.isOnActiveSpace
                && window.occlusionState.contains(.visible) && window.screen?.frame == window.frame
                && NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid()
            if let pending {
                guard pending.duration(to: now) < .seconds(5) else {
                    cancel()
                    return
                }
                guard front, view.drawn, pending.duration(to: now) >= .milliseconds(100) else {
                    return
                }
                self.pending = nil
                do {
                    try FileHandle.standardOutput.write(contentsOf: Data("READY \(display)\n".utf8))
                } catch {
                    disconnected = .now
                    cancel()
                    return
                }
            } else if !front {
                cancel()
                return
            }
        }
        guard let panel = command() else { return }
        guard pending == nil else { exit(2) }
        view.panel = panel
        if !window.isVisible {
            NSApp.presentationOptions = [.hideDock, .hideMenuBar]
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
        window.display()
        pending = ContinuousClock.now
    }

    static func run() -> Int32 {
        guard ProcessInfo.processInfo.environment["RECALL_VISUAL_FIXTURE"] == "1",
            Bundle.main.bundleIdentifier == "org.example.RecallVisualFixture",
            Bundle.main.bundleURL.pathExtension == "app"
        else { return 2 }
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        guard app.setActivationPolicy(.regular), let screen = NSScreen.screens.first else {
            return 2
        }
        let fixture = Fixture(screen: screen)
        guard fixture.singleDisplay else { return 2 }
        app.delegate = fixture
        withExtendedLifetime(fixture) { app.run() }
        return 0
    }
}

@main
private enum Pattern {
    @MainActor
    static func main() {
        let args = CommandLine.arguments
        guard args.count >= 2 else { exit(2) }
        do {
            switch args[1] {
            case "jpeg" where args.count == 3 || args.count == 5:
                let panel = try Panel(args[2])
                let width = args.count == 5 ? Int(args[3]) ?? 0 : 960
                let height = args.count == 5 ? Int(args[4]) ?? 0 : 600
                let data = try JPEG.encode(width, height, draw: panel.draw)
                try FileHandle.standardOutput.write(contentsOf: data)
            case "match" where args.count == 3:
                let panel = try Panel(args[2])
                exit(try panel.matches(JPEG.read()) ? 0 : 1)
            case "check" where args.count == 2:
                let passed = (try? JPEG.check()) == true
                print(passed ? "Visual pattern checks passed" : "Visual pattern checks failed")
                exit(passed ? 0 : 1)
            case "show" where args.count == 2:
                exit(Fixture.run())
            default:
                exit(2)
            }
        } catch {
            exit(2)
        }
    }
}
