import AVFoundation
import AppKit
import ApplicationServices

setbuf(stdout, nil)
guard ProcessInfo.processInfo.environment["RECALL_CLOUD_JOB"] == "1" || Bundle.main.bundleIdentifier == "test.example.meeting" || Bundle.main.bundleIdentifier == "test.example.editor" else {
    print("Only for cloud Macs. Nothing was opened.")
    exit(3)
}
let args = CommandLine.arguments
let words = "the plan for garden budget needs another look before spring because our supplier moved every delivery and nobody told the team about new prices so we should compare both offers then decide which one fits a smaller office while keeping some money for travel training and repairs".split(separator: " ").map(String.init)

struct Pick {
    var seed: UInt64
    mutating func next(_ limit: Int) -> Int {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((seed >> 33) % UInt64(limit))
    }
    mutating func word() -> String { words[next(words.count)] }
}

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func press(_ pid: Int32, _ title: String) -> Int32 {
    var queue = attribute(AXUIElementCreateApplication(pid), "AXWindows") as? [AXUIElement] ?? []
    var index = 0
    while index < queue.count, index < 1500 {
        let item = queue[index]
        if attribute(item, "AXRole") as? String == "AXButton", ["AXTitle", "AXDescription"].contains(where: { attribute(item, $0) as? String == title }) {
            return AXUIElementPerformAction(item, "AXPress" as CFString).rawValue
        }
        queue += attribute(item, "AXChildren") as? [AXUIElement] ?? []
        index += 1
    }
    return -99
}

func texts(_ pid: Int32) {
    var queue = attribute(AXUIElementCreateApplication(pid), "AXWindows") as? [AXUIElement] ?? []
    print("WINDOWS \(queue.count)")
    var index = 0, found: [String] = []
    while index < queue.count, index < 1500 {
        for name in ["AXTitle", "AXValue"] {
            if let text = attribute(queue[index], name) as? String, !text.isEmpty { found.append(String(text.prefix(220))) }
        }
        queue += attribute(queue[index], "AXChildren") as? [AXUIElement] ?? []
        index += 1
    }
    print("TEXTS " + found.prefix(60).joined(separator: " | ").replacingOccurrences(of: "\n", with: " "))
}

func menu(_ pid: Int32, choosing title: String? = nil) {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 2)
    guard let bar = attribute(app, "AXExtrasMenuBar"), CFGetTypeID(bar) == AXUIElementGetTypeID(),
        let item = (attribute(bar as! AXUIElement, "AXChildren") as? [AXUIElement])?.first
    else { return print("MENU none") }
    AXUIElementSetMessagingTimeout(item, 2)
    print("ICON \(attribute(item, "AXDescription") as? String ?? "?") value \(attribute(item, "AXValue") as? String ?? "?")")
    DispatchQueue.global().async { AXUIElementPerformAction(item, "AXPress" as CFString) }
    var menus: [AXUIElement] = []
    for _ in 0..<20 where menus.isEmpty {
        usleep(200_000)
        menus = attribute(item, "AXChildren") as? [AXUIElement] ?? []
    }
    usleep(500_000)
    guard let open = menus.first else { return print("MENU did not open") }
    let rows = attribute(open, "AXChildren") as? [AXUIElement] ?? []
    print("MENU " + rows.compactMap { attribute($0, "AXTitle") as? String }.filter { !$0.isEmpty }.joined(separator: " | "))
    if let title, let row = rows.first(where: { (attribute($0, "AXTitle") as? String)?.hasPrefix(title) == true }) {
        print("CHOSE \(title) \(AXUIElementPerformAction(row, "AXPress" as CFString).rawValue)")
        usleep(300_000)
        return
    }
    AXUIElementPerformAction(open, "AXCancel" as CFString)
    usleep(300_000)
}

func hog(_ megabytes: Int) {
    let size = megabytes << 20
    guard let memory = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0), memory != MAP_FAILED else { return print("HOG failed") }
    arc4random_buf(memory, size)
    print("HOG \(megabytes) MB locked \(mlock(memory, size) == 0)")
    while true { sleep(60) }
}

func running(_ bundle: String) -> NSRunningApplication? {
    NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first
}

func frontPID() -> Int32 {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.first { $0["kCGWindowLayer"] as? Int == 0 }?["kCGWindowOwnerPID"] as? Int32 ?? -1
}

final class Hands {
    var typed = 0, scrolled = 0, moved = 0, refocused = 0, missed = 0
    let source = CGEventSource(stateID: .hidSystemState)

    func focus(_ bundle: String) -> Bool {
        guard let app = running(bundle) else { missed += 1; return false }
        if frontPID() == app.processIdentifier { return true }
        refocused += 1
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-b", bundle]
        try? open.run()
        open.waitUntilExit()
        for _ in 0..<20 {
            if frontPID() == app.processIdentifier { return true }
            usleep(100_000)
        }
        missed += 1
        return false
    }

    func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
            usleep(15_000)
        }
    }

    func type(_ text: String, pause: UInt32) {
        for letter in text {
            let unit = Array(String(letter).utf16)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                event?.flags = []
                event?.keyboardSetUnicodeString(stringLength: unit.count, unicodeString: unit)
                event?.post(tap: .cghidEventTap)
            }
            typed += 1
            usleep(pause)
        }
    }

    func move(_ x: Int, _ y: Int) {
        moved += 1
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    func scroll(_ lines: Int32) {
        scrolled += 1
        CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
    }
}

func drive(_ kind: String, _ seconds: Double, _ base: String, _ flag: String, _ meeting: String) {
    let hands = Hands()
    var pick = Pick(seed: UInt64(kind.utf8.reduce(7) { $0 * 31 + Int($1) }))
    let end = Date().addingTimeInterval(seconds)
    let editor = "com.apple.TextEdit", web = "com.apple.Safari", shell = "com.apple.Terminal"
    var step = 0
    func left() -> Bool { Date() < end }
    func rest(_ time: Double) { usleep(UInt32(max(0, min(time, end.timeIntervalSinceNow)) * 1_000_000)) }
    func visit() {
        guard hands.focus(web) else { return }
        hands.key(37, .maskCommand)
        hands.type("\(base)/page\(pick.next(12)).html?\(kind)\(step)", pause: 8_000)
        hands.key(36)
        hands.move(620 + pick.next(60), 420)
    }
    switch kind {
    case "write":
        while left() {
            guard hands.focus(editor) else { rest(1); continue }
            for _ in 0..<12 where left() { hands.type(pick.word() + " ", pause: 170_000) }
            hands.key(36)
            rest(Double(1 + pick.next(4)))
            step += 1
        }
    case "web":
        while left() {
            visit()
            rest(3)
            for _ in 0..<12 where left() {
                if hands.focus(web) { for _ in 0..<6 { hands.scroll(-3); usleep(40_000) } }
                rest(Double(2 + pick.next(3)))
            }
            step += 1
        }
    case "terminal":
        FileManager.default.createFile(atPath: flag, contents: nil)
        _ = hands.focus(shell)
        while left() { hands.move(400 + step % 40, 400); step += 1; rest(6) }
        try? FileManager.default.removeItem(atPath: flag)
    case "switch":
        while left() {
            let turn = step % 3
            if turn == 1, step % 6 == 1 { visit() } else { _ = hands.focus([editor, web, shell][turn]) }
            hands.move(500 + step % 50, 380)
            if turn == 0, frontPID() == running(editor)?.processIdentifier ?? -2 { hands.type(pick.word() + " ", pause: 120_000) }
            if turn == 1 { hands.scroll(-4) }
            step += 1
            rest(6)
        }
    case "still":
        _ = hands.focus(web)
        while left() { hands.move(600 + step % 2, 400); step += 1; rest(8) }
    case "nobody":
        rest(seconds)
    case "call":
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = [meeting]
        try? open.run()
        open.waitUntilExit()
        rest(2)
        while left() { hands.move(640 + step % 30, 700); step += 1; rest(5) }
        running("test.example.meeting")?.terminate()
    default: break
    }
    print("DID \(kind) typed \(hands.typed) scrolled \(hands.scrolled) moved \(hands.moved) refocused \(hands.refocused) missed \(hands.missed)")
}

@MainActor
final class Meeting: NSObject, NSApplicationDelegate, AVAudioPlayerDelegate {
    var window: NSWindow?
    var tiles: [CALayer] = []
    var player: AVAudioPlayer?
    var files: [URL] = []
    var turn = 0, frame = 0
    let note = URL(fileURLWithPath: Bundle.main.bundlePath).deletingLastPathComponent().appendingPathComponent("meeting.log")

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 80, width: 1080, height: 660), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Planning call"
        window.backgroundColor = .black
        let view = window.contentView ?? NSView()
        view.wantsLayer = true
        for index in 0..<2 {
            let tile = CAGradientLayer()
            tile.frame = NSRect(x: 20 + index * 530, y: 60, width: 510, height: 560)
            tile.cornerRadius = 12
            view.layer?.addSublayer(tile)
            let face = CALayer()
            face.frame = NSRect(x: 155, y: 180, width: 200, height: 240)
            face.cornerRadius = 100
            face.backgroundColor = NSColor.systemOrange.cgColor
            tile.addSublayer(face)
            tiles.append(tile)
            let name = NSTextField(labelWithString: ["Speaker one", "Speaker two"][index])
            name.textColor = .white
            name.frame = NSRect(x: 30 + index * 530, y: 30, width: 200, height: 20)
            view.addSubview(name)
        }
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
        let folder = Bundle.main.resourceURL ?? URL(fileURLWithPath: "/")
        files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "aiff" }.sorted { $0.path < $1.path }
        speak()
        let timer = Timer(timeInterval: 1.0 / 15, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.draw() } }
        RunLoop.main.add(timer, forMode: .common)
    }

    var last = Date(), late = 0, worst = 0.0
    func draw() {
        frame += 1
        let gap = Date().timeIntervalSince(last)
        last = Date()
        if frame > 15 {
            worst = max(worst, gap)
            if gap > 0.2 { late += 1 }
        }
        if frame % 15 == 0 { try? "frames \(frame) late \(late) worst_ms \(Int(worst * 1000)) turn \(turn)\n".write(to: note, atomically: true, encoding: .utf8) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, tile) in tiles.enumerated() {
            let phase = Double(frame) / 11 + Double(index) * 2
            (tile as? CAGradientLayer)?.colors = [
                NSColor(hue: 0.55 + 0.04 * sin(phase / 9), saturation: 0.5, brightness: 0.5, alpha: 1).cgColor,
                NSColor(hue: 0.62, saturation: 0.4, brightness: 0.3, alpha: 1).cgColor,
            ]
            tile.sublayers?.first?.position = CGPoint(x: 255 + 14 * sin(phase), y: 300 + 9 * cos(phase * 1.3))
        }
        CATransaction.commit()
    }

    func speak() {
        guard !files.isEmpty else { return }
        player = try? AVAudioPlayer(contentsOf: files[turn % files.count])
        player?.delegate = self
        let started = player?.play() ?? false
        _ = started
        turn += 1
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { MainActor.assumeIsolated { self.speak() } }
    }
}

@MainActor
final class Editor: NSObject, NSApplicationDelegate {
    var window: NSWindow?
    let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 700, height: 480))
    var lines: [String] = [], slot = 0
    let syllables = ["ka", "lo", "mi", "ra", "ten", "vo", "shi", "bra", "qu", "del", "por", "sun", "ex", "ti", "gan", "wu"]

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentRect: NSRect(x: 60, y: 90, width: 700, height: 480), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Garden notes"
        view.font = .systemFont(ofSize: 15)
        window.contentView = view
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.write() } }
        RunLoop.main.add(timer, forMode: .common)
    }

    func write() {
        let now = Int(Date().timeIntervalSince1970) / 5
        guard now != slot else { return }
        slot = now
        let parts = (0..<8).map { syllables[(now >> (4 * (7 - $0))) & 15] }
        lines.append("note " + parts[0..<4].joined() + " " + parts[4..<8].joined())
        view.string = "Garden notes\n\n" + lines.suffix(8).joined(separator: "\n")
    }
}

if Bundle.main.bundleIdentifier == "test.example.editor" {
    let app = NSApplication.shared
    let editor = MainActor.assumeIsolated { Editor() }
    app.delegate = editor
    app.setActivationPolicy(.regular)
    app.run()
} else if args.count == 3, args[1] == "menu", let pid = Int32(args[2]) {
    menu(pid)
} else if args.count == 4, args[1] == "choose", let pid = Int32(args[2]) {
    menu(pid, choosing: args[3])
} else if args.count == 3, args[1] == "texts", let pid = Int32(args[2]) {
    texts(pid)
} else if args.count == 3, args[1] == "hog", let size = Int(args[2]) {
    hog(size)
} else if args.count == 3, args[1] == "front" {
    print("FRONT \(Hands().focus(args[2]))")
} else if Bundle.main.bundleIdentifier == "test.example.meeting" {
    let app = NSApplication.shared
    let meeting = MainActor.assumeIsolated { Meeting() }
    app.delegate = meeting
    app.setActivationPolicy(.regular)
    app.run()
} else if args.count == 2, args[1] == "access" {
    print("ACCESS accessibility \(AXIsProcessTrusted()) screen \(CGPreflightScreenCaptureAccess()) post \(CGPreflightPostEventAccess()) mic \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)")
} else if args.count == 4, args[1] == "press", let pid = Int32(args[2]) {
    print("PRESS \(args[3]) \(press(pid, args[3]))")
} else if args.count == 7, args[1] == "drive", let seconds = Double(args[3]) {
    drive(args[2], seconds, args[4], args[5], args[6])
} else if args.count == 2, args[1] == "windows" {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for window in list where (window["kCGWindowLayer"] as? Int ?? 0) < 25 {
        print("WINDOW \(window["kCGWindowOwnerName"] ?? "?") \(window["kCGWindowBounds"] ?? "")".replacingOccurrences(of: "\n", with: " "))
    }
}
