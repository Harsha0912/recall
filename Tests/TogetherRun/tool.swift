import AVFoundation
import AppKit
import ApplicationServices

setbuf(stdout, nil)
let args = CommandLine.arguments
let bundle = Bundle.main.bundleIdentifier ?? ""

func color(_ hex: String) -> NSColor {
    let value = Int(hex, radix: 16) ?? 0
    return NSColor(srgbRed: Double(value >> 16) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255, alpha: 1)
}

@MainActor
final class Stage: NSObject, NSApplicationDelegate {
    var window: NSWindow?
    var player: AVAudioPlayer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentRect: NSRect(x: 240, y: 140, width: 800, height: 520), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Page \(args[1])"
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 520))
        view.wantsLayer = true
        view.layer?.backgroundColor = color(args[2]).cgColor
        let text = NSTextView(frame: NSRect(x: 20, y: 330, width: 760, height: 170))
        text.drawsBackground = false
        text.isEditable = false
        text.font = .systemFont(ofSize: 15)
        text.string = (1...6).map { "Entry \($0) about \(args[1]): the garden budget needs another look." }.joined(separator: "\n")
        view.addSubview(text)
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        self.window = window
        NSApplication.shared.activate(ignoringOtherApps: true)
        if args.count > 4 {
            player = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: args[4]))
            player?.numberOfLoops = 5
            player?.play()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (Double(args[3]) ?? 5)) { exit(0) }
    }
}

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}
func words(_ element: AXUIElement, _ name: String) -> String { attribute(element, name) as? String ?? "" }
func children(_ element: AXUIElement) -> [AXUIElement] { attribute(element, "AXChildren") as? [AXUIElement] ?? [] }

func everything(_ pid: Int32) -> [AXUIElement] {
    var queue = attribute(AXUIElementCreateApplication(pid), "AXWindows") as? [AXUIElement] ?? []
    var index = 0
    while index < queue.count, index < 3000 { queue += children(queue[index]); index += 1 }
    return queue
}

func press(_ pid: Int32, _ title: String) -> Bool {
    for item in everything(pid) where words(item, "AXRole") == "AXButton" {
        guard words(item, "AXTitle") == title || words(item, "AXDescription") == title
            || title == "Close" && words(item, "AXSubrole") == "AXCloseButton"
        else { continue }
        AXUIElementSetMessagingTimeout(item, 2)
        AXUIElementPerformAction(item, "AXPress" as CFString)
        return true
    }
    return false
}

func menu(_ pid: Int32, _ path: [String]) -> Bool {
    guard let bar = attribute(AXUIElementCreateApplication(pid), "AXExtrasMenuBar"), let top = children(bar as! AXUIElement).first else { return false }
    AXUIElementSetMessagingTimeout(top, 1)
    AXUIElementPerformAction(top, "AXPress" as CFString)
    usleep(800_000)
    var level = children(top)
    for (index, name) in path.enumerated() {
        guard let list = level.first, let item = children(list).first(where: { words($0, "AXTitle").hasPrefix(name) }) else {
            if let list = level.first { AXUIElementPerformAction(list, "AXCancel" as CFString) }
            return false
        }
        AXUIElementSetMessagingTimeout(item, 1)
        AXUIElementPerformAction(item, "AXPress" as CFString)
        if index < path.count - 1 { usleep(500_000); level = children(item) }
    }
    return true
}

let source = CGEventSource(stateID: .hidSystemState)
func key(_ code: CGKeyCode, _ flags: CGEventFlags) {
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
        event?.flags = flags
        event?.post(tap: .cghidEventTap)
        usleep(30_000)
    }
}
func write(_ text: String) {
    for letter in text {
        let unit = Array(String(letter).utf16)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
            event?.flags = []
            event?.keyboardSetUnicodeString(stringLength: unit.count, unicodeString: unit)
            event?.post(tap: .cghidEventTap)
        }
        usleep(12_000)
    }
}

func shares(_ path: String, _ wanted: [(String, [Int])]) -> [String: Double] {
    guard let image = NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [:] }
    let (width, height) = (160, 100)
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
        let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return [:] }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    var counts: [String: Int] = [:]
    for index in 0..<(width * height) {
        let pixel = (0..<3).map { Int(pixels[index * 4 + $0]) }
        for (name, target) in wanted where zip(pixel, target).allSatisfy({ abs($0 - $1) <= 42 }) { counts[name, default: 0] += 1 }
    }
    return counts.mapValues { Double($0) / Double(width * height) }
}

if bundle.hasPrefix("test.example."), args.count >= 4 {
    let app = NSApplication.shared
    let stage = MainActor.assumeIsolated { Stage() }
    app.delegate = stage
    app.setActivationPolicy(.regular)
    app.run()
    exit(0)
}
guard ProcessInfo.processInfo.environment["RECALL_CLOUD_JOB"] == "1", args.count > 1 else {
    print("Only for cloud Macs. Nothing was opened.")
    exit(3)
}
let pid = args.count > 2 ? Int32(args[2]) ?? 0 : 0
switch args[1] {
case "access":
    print(AXIsProcessTrusted() && CGPreflightScreenCaptureAccess() && CGPreflightPostEventAccess())
case "press": print(press(pid, args[3]))
case "menu": print(menu(pid, Array(args[3...])))
case "type":
    let field = everything(pid).first { ["AXTextField", "AXSearchField"].contains(words($0, "AXRole")) }
    print(field.map { AXUIElementSetAttributeValue($0, "AXValue" as CFString, args[3] as CFString) == .success } ?? false)
case "tree":
    for item in everything(pid) where !["AXTextField", "AXSearchField"].contains(words(item, "AXRole")) {
        let line = ["AXRole", "AXTitle", "AXDescription", "AXValue"].map { words(item, $0) }.filter { !$0.isEmpty }.joined(separator: " | ")
        if line.contains("|") { print(line.replacingOccurrences(of: "\n", with: " ").prefix(900)) }
    }
case "close-page":
    if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.Safari" { key(13, .maskCommand) }
    print(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
case "private":
    key(45, [.maskCommand, .maskShift])
    usleep(1_800_000)
    key(37, .maskCommand)
    usleep(300_000)
    write(args[2])
    key(36, [])
case "front":
    NSRunningApplication(processIdentifier: pid)?.activate()
    usleep(500_000)
    print(NSWorkspace.shared.frontmostApplication?.processIdentifier == pid)
case "colors":
    let wanted = args[2].split(separator: ",").map { pair -> (String, [Int]) in
        let parts = pair.split(separator: "=")
        let value = Int(parts[1], radix: 16) ?? 0
        return (String(parts[0]), [value >> 16, value >> 8 & 255, value & 255])
    }
    for path in args[3...] {
        let found = shares(path, wanted).filter { $0.value >= 0.12 }
        print(path, found.sorted { $0.key < $1.key }.map { "\($0.key)=\(Int($0.value * 100))" }.joined(separator: " "))
    }
case "windows":
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    print(list.filter { $0["kCGWindowOwnerPID"] as? Int32 == pid }.map { "\($0["kCGWindowName"] ?? "") layer \($0["kCGWindowLayer"] ?? 0)" }.joined(separator: "; "))
case "small":
    for path in args[2...] {
        guard let image = NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
            let context = CGContext(data: nil, width: 96, height: 60, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { continue }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: 96, height: 60))
        guard let small = context.makeImage(),
            let data = NSBitmapImageRep(cgImage: small).representation(using: .jpeg, properties: [.compressionFactor: 0.6])
        else { continue }
        print(URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent, data.base64EncodedString())
    }
default: print("unknown")
}
