import AppKit
import ApplicationServices
import ScreenCaptureKit
import UniformTypeIdentifiers

setvbuf(stdout, nil, _IOLBF, 0)
guard ProcessInfo.processInfo.environment["RECALL_CLOUD_JOB"] == "1", CommandLine.arguments.count > 1,
    let pid = Int32(CommandLine.arguments[1])
else {
    print("Only for cloud Macs. Nothing was pressed.")
    exit(3)
}
let recall = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(recall, 3)

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}
func children(_ element: AXUIElement, _ name: String = "AXChildren") -> [AXUIElement] {
    attribute(element, name) as? [AXUIElement] ?? []
}
func string(_ element: AXUIElement, _ name: String) -> String { attribute(element, name) as? String ?? "" }
func names(_ element: AXUIElement) -> [String] {
    ["AXTitle", "AXDescription", "AXValue", "AXIdentifier"].map { string(element, $0) }.filter { !$0.isEmpty }
}
func frame(_ element: AXUIElement) -> CGRect? {
    var origin = CGPoint.zero
    var size = CGSize.zero
    guard let a = attribute(element, "AXPosition"), let b = attribute(element, "AXSize"),
        AXValueGetValue(a as! AXValue, .cgPoint, &origin), AXValueGetValue(b as! AXValue, .cgSize, &size)
    else { return nil }
    return CGRect(origin: origin, size: size)
}
func windows() -> [AXUIElement] {
    children(recall, "AXWindows").filter { (frame($0)?.height ?? 0) > 60 }
}
func everything(limit: Int = 4000) -> [AXUIElement] {
    var queue = windows()
    var index = 0
    while index < queue.count, index < limit {
        queue += children(queue[index])
        index += 1
    }
    return queue
}
func post(_ type: CGEventType, _ point: CGPoint) {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
        .post(tap: .cghidEventTap)
}
func pause(_ seconds: Double) { usleep(UInt32(max(0, seconds) * 1_000_000)) }
func flags(_ text: String) -> CGEventFlags {
    var result: CGEventFlags = []
    for (letter, flag) in [
        ("c", CGEventFlags.maskCommand), ("s", .maskShift), ("o", .maskAlternate), ("t", .maskControl),
    ] where text.contains(letter) { result.insert(flag) }
    return result
}
func press(_ code: CGKeyCode, _ flags: CGEventFlags, hold: Double = 0.03) {
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
        event?.flags = flags
        event?.post(tap: .cghidEventTap)
        pause(hold)
    }
}
func tapFn() {
    for down in [true, false] {
        let event = CGEvent(source: nil)
        event?.type = .flagsChanged
        event?.setIntegerValueField(.keyboardEventKeycode, value: 63)
        event?.flags = down ? .maskSecondaryFn : []
        event?.post(tap: .cghidEventTap)
        pause(0.08)
    }
}
func rectangle(_ rect: CGRect?) -> Any {
    guard let rect else { return NSNull() }
    return [Double(rect.minX), Double(rect.minY), Double(rect.width), Double(rect.height)]
}
func onScreen() -> [[String: Any]] {
    let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return rows.prefix(30).map { row in
        let box = row["kCGWindowBounds"] as? [String: Double] ?? [:]
        return [
            "owner": row["kCGWindowOwnerName"] ?? "", "pid": row["kCGWindowOwnerPID"] ?? 0,
            "layer": row["kCGWindowLayer"] ?? 0,
            "bundle": (row["kCGWindowOwnerPID"] as? Int32).flatMap {
                NSRunningApplication(processIdentifier: $0)?.bundleIdentifier
            } ?? "none",
            "frame": ["X", "Y", "Width", "Height"].map { box[$0] ?? -1 },
        ] as [String: Any]
    }
}

nonisolated(unsafe) var display: SCDisplay?

func shoot(_ path: String, cursor: Bool) -> Bool {
    let ready = DispatchSemaphore(value: 0)
    if display == nil {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
            display = content?.displays.first
            ready.signal()
        }
        _ = ready.wait(timeout: .now() + 10)
    }
    guard let display else { return false }
    let configuration = SCStreamConfiguration()
    configuration.width = display.width
    configuration.height = display.height
    configuration.showsCursor = cursor
    nonisolated(unsafe) var picture: CGImage?
    SCScreenshotManager.captureImage(
        contentFilter: SCContentFilter(display: display, excludingWindows: []), configuration: configuration
    ) { image, _ in
        picture = image
        ready.signal()
    }
    _ = ready.wait(timeout: .now() + 10)
    guard let picture,
        let file = CGImageDestinationCreateWithURL(
            URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { return false }
    CGImageDestinationAddImage(file, picture, nil)
    return CGImageDestinationFinalize(file)
}

func answer(_ words: [String]) -> Any {
    func number(_ index: Int) -> Double { index < words.count ? Double(words[index]) ?? 0 : 0 }
    switch words[0] {
    case "access":
        return [
            "trusted": AXIsProcessTrusted(), "screen": CGPreflightScreenCaptureAccess(),
            "post": CGPreflightPostEventAccess(),
            "display": rectangle(CGDisplayBounds(CGMainDisplayID())),
        ] as [String: Any]
    case "front":
        return NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
    case "key":
        press(CGKeyCode(number(1)), flags(words.count > 2 ? words[2] : ""))
        return true
    case "type":
        for letter in words[2...].joined(separator: "\t") {
            let unit = Array(String(letter).utf16)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                event?.flags = []
                event?.keyboardSetUnicodeString(stringLength: unit.count, unicodeString: unit)
                event?.post(tap: .cghidEventTap)
                pause(0.015)
            }
            pause(number(1) - 0.03)
        }
        return true
    case "fn":
        tapFn()
        return true
    case "shot":
        return shoot(words[1], cursor: words[2] == "yes")
    case "move":
        post(.mouseMoved, CGPoint(x: number(1), y: number(2)))
        return true
    case "wander":
        let begin = Date()
        while Date().timeIntervalSince(begin) < number(1) {
            let turn = Date().timeIntervalSince(begin) * Double.pi
            post(.mouseMoved, CGPoint(x: number(2) + 60 * cos(turn), y: number(3) + 40 * sin(turn)))
            pause(0.02)
        }
        return [begin.timeIntervalSince1970, Date().timeIntervalSince1970]
    case "click":
        for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            post(type, CGPoint(x: number(1), y: number(2)))
            pause(0.05)
        }
        return true
    case "drag":
        let from = CGPoint(x: number(1), y: number(2))
        let to = CGPoint(x: number(3), y: number(4))
        post(.mouseMoved, from)
        pause(0.1)
        post(.leftMouseDown, from)
        pause(0.1)
        for step in 1...20 {
            let part = Double(step) / 20
            post(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part))
            pause(0.03)
        }
        post(.leftMouseUp, to)
        return true
    case "panel":
        return windows().map { ["title": string($0, "AXTitle"), "frame": rectangle(frame($0))] as [String: Any] }
    case "find":
        let wanted = words[1...].joined(separator: "\t")
        guard let found = everything().first(where: { names($0).contains(wanted) }) else { return NSNull() }
        return rectangle(frame(found))
    case "press":
        let wanted = words[1...].joined(separator: "\t")
        for item in everything() where names(item).contains(wanted) {
            if AXUIElementPerformAction(item, "AXPress" as CFString) == .success { return true }
        }
        return false
    case "switch":
        let wanted = words[1...].joined(separator: "\t")
        let items = everything()
        guard let label = items.first(where: { names($0).contains(wanted) }).flatMap(frame) else { return NSNull() }
        let found = items.first { item in
            guard ["AXCheckBox", "AXSwitch"].contains(string(item, "AXRole")) || string(item, "AXSubrole") == "AXSwitch",
                let place = frame(item)
            else { return false }
            return abs(place.midY - label.midY) < 14
        }
        return rectangle(found.flatMap(frame))
    case "words":
        return Array(everything().flatMap(names).prefix(400)).map { String($0.prefix(200)) }
    case "menubar":
        guard let value = attribute(recall, "AXExtrasMenuBar") else { return [String]() }
        return children(value as! AXUIElement).flatMap(names)
    case "screen": return onScreen()
    default: return "unknown"
    }
}

while let line = readLine() {
    let result = answer(line.components(separatedBy: "\t"))
    let data = try! JSONSerialization.data(withJSONObject: ["answer": result], options: [.sortedKeys])
    print(String(data: data, encoding: .utf8)!)
}
