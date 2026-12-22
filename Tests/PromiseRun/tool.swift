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
    var password: NSSecureTextField?
    var card: NSTextField?
    let settings = ProcessInfo.processInfo.environment

    func applicationDidFinishLaunching(_ notification: Notification) {
        let place = (settings["STAGE_FRAME"] ?? "0.15,0.15,0.6,0.65").split(separator: ",").compactMap { Double($0) }
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let (width, height) = (screen.width * place[2], screen.height * place[3])
        let (left, bottom) = (screen.minX + screen.width * place[0], screen.minY + screen.height * place[1])
        let window = NSWindow(contentRect: NSRect(x: left, y: bottom, width: width, height: height), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Page \(args[1])"
        let view = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        view.wantsLayer = true
        view.layer?.backgroundColor = color(args[2]).cgColor
        let text = NSTextView(frame: NSRect(x: 20, y: height - 190, width: width - 40, height: 170))
        text.drawsBackground = false
        text.isEditable = false
        text.font = .systemFont(ofSize: 15)
        text.string = (1...6).map { "Entry \($0) about \(args[1]): the garden budget needs another look." }.joined(separator: "\n") + "\n" + (settings["STAGE_SHOWN"] ?? "")
        view.addSubview(text)
        window.contentView = view
        if let file = settings["STAGE_FORM"] { form(in: view, file) }
        window.makeKeyAndOrderFront(nil)
        self.window = window
        if let password { window.makeFirstResponder(password) }
        if settings["STAGE_BEHIND"] == nil { NSApplication.shared.activate(ignoringOtherApps: true) }
        if args.count > 4 {
            player = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: args[4]))
            player?.numberOfLoops = 5
            player?.play()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (Double(args[3]) ?? 5)) { exit(0) }
    }

    func form(in view: NSView, _ file: String) {
        for (index, name) in ["Password", "Card number"].enumerated() {
            let label = NSTextField(labelWithString: name)
            label.frame = NSRect(x: 20, y: 110 - Double(index) * 50, width: 110, height: 24)
            view.addSubview(label)
        }
        let password = NSSecureTextField(frame: NSRect(x: 140, y: 110, width: 340, height: 24))
        let card = NSTextField(frame: NSRect(x: 140, y: 60, width: 340, height: 24))
        password.nextKeyView = card
        view.addSubview(password)
        view.addSubview(card)
        self.password = password
        self.card = card
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                let lengths = [password.currentEditor()?.string.count ?? password.stringValue.count, card.currentEditor()?.string.count ?? card.stringValue.count]
                try? "\(lengths[0]) \(lengths[1])".write(toFile: file, atomically: true, encoding: .utf8)
            }
        }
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

if bundle.hasPrefix("test.example.") || bundle == "com.bitwarden.desktop", ProcessInfo.processInfo.environment["RECALL_CLOUD_JOB"] == "1", args.count >= 4 {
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
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { print(false); exit(0) }
    key(13, .maskCommand)
    print(true)
case "private":
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { print(false); exit(0) }
    key(45, [.maskCommand, .maskShift])
    usleep(1_800_000)
    key(37, .maskCommand)
    usleep(300_000)
    write(args[3])
    key(36, [])
    print(true)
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
case "write":
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { print(false); exit(0) }
    for (index, part) in args[3...].enumerated() {
        if index > 0 { key(48, []); usleep(400_000) }
        write(part)
    }
    print(true)
case "escape":
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { print(false); exit(0) }
    key(53, [])
    print(true)
case "click":
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
        let window = attribute(AXUIElementCreateApplication(pid), "AXFocusedWindow")
    else { print(false); exit(0) }
    var origin = CGPoint.zero
    var size = CGSize.zero
    guard let a = attribute(window as! AXUIElement, "AXPosition"), let b = attribute(window as! AXUIElement, "AXSize"),
        AXValueGetValue(a as! AXValue, .cgPoint, &origin), AXValueGetValue(b as! AXValue, .cgSize, &size)
    else { print(false); exit(0) }
    let point = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height * 0.7)
    for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(60_000)
    }
    print(true)
case "title":
    let window = attribute(AXUIElementCreateApplication(pid), "AXFocusedWindow").map { $0 as! AXUIElement }
    print(NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, "|", window.map { words($0, "AXTitle") } ?? "none")
case "locked":
    print((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false)
case "lock":
    typealias Lock = @convention(c) () -> Int32
    guard let library = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
        let symbol = dlsym(library, "SACLockScreenImmediate")
    else { key(12, [.maskCommand, .maskControl]); print("keys"); exit(0) }
    print(unsafeBitCast(symbol, to: Lock.self)())
default: print("unknown")
}
