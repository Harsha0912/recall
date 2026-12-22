import AppKit
import ApplicationServices

let args = CommandLine.arguments
guard ProcessInfo.processInfo.environment["RECALL_CLOUD_JOB"] == "1", args.count > 2, let pid = Int32(args[2]) else {
    print("Only for cloud Macs. Nothing was opened.")
    exit(3)
}
let app = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(app, 2)

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}
func words(_ element: AXUIElement, _ name: String) -> String? {
    let value = attribute(element, name)
    return (value as? String ?? (value as? URL)?.absoluteString).map { String($0.prefix(60)) }
}
func frame(_ element: AXUIElement) -> [Double]? {
    var origin = CGPoint.zero
    var size = CGSize.zero
    guard let a = attribute(element, "AXPosition"), let b = attribute(element, "AXSize"),
        AXValueGetValue(a as! AXValue, .cgPoint, &origin), AXValueGetValue(b as! AXValue, .cgSize, &size)
    else { return nil }
    return [origin.x, origin.y, size.width, size.height].map { (value: CGFloat) -> Double in (Double(value) * 10.0).rounded() / 10.0 }
}

func tree(_ window: AXUIElement, small: Bool) -> [String: Any] {
    var outside: [[String: Any]] = []
    var areas: [[String: Any]] = []
    var inside: [String: Int] = [:]
    var sample: [String] = []
    var count = 0
    var cut = false
    let began = Date()
    func visit(_ element: AXUIElement, _ depth: Int, _ parent: Int, _ inPage: Bool) {
        count += 1
        if count > 5000 || depth > 60 || Date().timeIntervalSince(began) > 15 { cut = true; return }
        let role = words(element, "AXRole")
        let kids = attribute(element, "AXChildren") as? [AXUIElement]
        let page = role == "AXWebArea"
        var index = parent
        if page {
            var row: [String: Any] = ["parent": parent, "nested": inPage, "kids": kids?.count ?? -1]
            for (key, name) in [("url", "AXURL"), ("name", "AXTitle"), ("label", "AXDescription")] { row[key] = words(element, name) }
            row["frame"] = frame(element)
            areas.append(row)
        } else if inPage {
            inside[role ?? "none", default: 0] += 1
            if sample.count < 4, role == "AXStaticText", let text = words(element, "AXValue") { sample.append(text) }
        } else {
            index = outside.count
            var row: [String: Any] = ["i": index, "p": parent, "r": role ?? "", "k": kids?.count ?? -1]
            if !small {
                row["f"] = frame(element)
                for (key, name) in [("s", "AXSubrole"), ("t", "AXTitle"), ("d", "AXDescription"), ("v", "AXValue")] {
                    if let text = words(element, name), !text.isEmpty { row[key] = text }
                }
            }
            outside.append(row)
        }
        for kid in kids ?? [] { visit(kid, depth + 1, index, inPage || page) }
    }
    visit(window, 0, -1, false)
    var result: [String: Any] = ["areas": areas, "inside": inside, "sample": sample, "count": count, "cut": cut, "ms": Int(Date().timeIntervalSince(began) * 1000), "outsideCount": outside.count]
    if !small { result["outside"] = outside }
    return result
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

func front() -> Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }

switch args[1] {
case "access":
    print(AXIsProcessTrusted() && CGPreflightPostEventAccess())
case "front":
    NSRunningApplication(processIdentifier: pid)?.activate()
    usleep(300_000)
    print(front())
case "ask":
    print(AXUIElementSetAttributeValue(app, args[3] as CFString, kCFBooleanTrue).rawValue)
case "key":
    guard front(), let code = CGKeyCode(args[3]) else { print(false); exit(0) }
    var flags: CGEventFlags = []
    for (letter, flag) in [("c", CGEventFlags.maskCommand), ("s", .maskShift), ("o", .maskAlternate), ("t", .maskControl)] where args.count > 4 && args[4].contains(letter) { flags.insert(flag) }
    let source = CGEventSource(stateID: .hidSystemState)
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
        event?.flags = flags
        event?.post(tap: .cghidEventTap)
        usleep(40_000)
    }
    print(true)
case "colors":
    let wanted = args[3].split(separator: ",").map { pair -> (String, [Int]) in
        let parts = pair.split(separator: "=")
        let value = Int(parts[1], radix: 16) ?? 0
        return (String(parts[0]), [value >> 16, value >> 8 & 255, value & 255])
    }
    for path in args[4...] {
        let found = shares(path, wanted).filter { $0.value >= 0.12 }
        print(path, found.sorted { $0.key < $1.key }.map { "\($0.key)=\(Int($0.value * 100))" }.joined(separator: " "))
    }
case "write":
    guard front() else { print(false); exit(0) }
    for letter in args[3] {
        let unit = Array(String(letter).utf16)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
            event?.flags = []
            event?.keyboardSetUnicodeString(stringLength: unit.count, unicodeString: unit)
            event?.post(tap: .cghidEventTap)
        }
        usleep(15_000)
    }
    print(true)
case "click":
    guard front(), let x = Double(args[3]), let y = Double(args[4]) else { print(false); exit(0) }
    for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(60_000)
    }
    print(true)
case "move":
    guard front(), let x = Double(args[3]), let y = Double(args[4]) else { print(false); exit(0) }
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)?.post(tap: .cghidEventTap)
    print(true)
case "full":
    guard let window = (attribute(app, "AXWindows") as? [AXUIElement])?.first else { print(-1); exit(0) }
    print(AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, (args[3] == "on") as CFBoolean).rawValue)
case "light":
    for path in args[3...] {
        guard let image = NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
        let (width, height) = (320, 200)
        var gray = [UInt8](repeating: 0, count: width * height)
        guard let context = CGContext(data: &gray, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { continue }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let sorted = gray.sorted()
        print(path, sorted.reduce(0) { $0 + Int($1) } / sorted.count, sorted[sorted.count * 99 / 100], sorted.last ?? 0, gray.filter { $0 > 24 }.count)
    }
case "about":
    var queue = attribute(app, "AXWindows") as? [AXUIElement] ?? []
    var index = 0
    var found: [[String: String]] = []
    while index < queue.count, index < 3000 {
        let item = queue[index]
        index += 1
        queue += attribute(item, "AXChildren") as? [AXUIElement] ?? []
        guard args[3...].contains(words(item, "AXSubrole") ?? "") || args[3...].contains(words(item, "AXRole") ?? "") else { continue }
        var names: CFArray?
        AXUIElementCopyAttributeNames(item, &names)
        var row: [String: String] = [:]
        for name in names as? [String] ?? [] where name != "AXChildren" {
            row[name] = attribute(item, name).map { String("\($0)".prefix(160)) } ?? "none"
        }
        found.append(row)
    }
    print(String(data: try! JSONSerialization.data(withJSONObject: found, options: [.sortedKeys]), encoding: .utf8)!)
case "press":
    var queue = attribute(app, "AXWindows") as? [AXUIElement] ?? []
    var index = 0
    while index < queue.count, index < 3000 {
        let item = queue[index]
        if ["AXButton", "AXCheckBox"].contains(words(item, "AXRole") ?? ""), words(item, "AXTitle") == args[3] || words(item, "AXDescription") == args[3] {
            print(AXUIElementPerformAction(item, "AXPress" as CFString) == .success)
            exit(0)
        }
        queue += attribute(item, "AXChildren") as? [AXUIElement] ?? []
        index += 1
    }
    print(false)
case "titles":
    let shown = (attribute(app, "AXWindows") as? [AXUIElement] ?? []).map { ["title": words($0, "AXTitle") ?? "none", "frame": frame($0) ?? []] as [String: Any] }
    let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    let listed = rows.filter { $0["kCGWindowOwnerPID"] as? Int32 == pid }.map { row -> [String: Any] in
        let box = row["kCGWindowBounds"] as? [String: Double] ?? [:]
        return ["id": row["kCGWindowNumber"] ?? -1, "layer": row["kCGWindowLayer"] ?? -1, "title": row["kCGWindowName"] ?? "none", "frame": ["X", "Y", "Width", "Height"].map { box[$0] ?? -1 }]
    }
    print(String(data: try! JSONSerialization.data(withJSONObject: ["accessibility": shown, "list": listed], options: [.sortedKeys]), encoding: .utf8)!)
case "map", "small":
    var result: [String: Any] = ["front": front()]
    if let focused = attribute(app, "AXFocusedWindow") {
        let window = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(window, 2)
        var about: [String: Any] = ["full": attribute(window, "AXFullScreen") as? Bool ?? false]
        for (key, name) in [("title", "AXTitle"), ("document", "AXDocument"), ("role", "AXRole"), ("subrole", "AXSubrole")] { about[key] = words(window, name) }
        about["frame"] = frame(window)
        result["window"] = about
        result["tree"] = tree(window, small: args[1] == "small")
    }
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    result["windows"] = list.filter { $0["kCGWindowOwnerPID"] as? Int32 == pid }.map { row -> [String: Any] in
        let box = row["kCGWindowBounds"] as? [String: Double] ?? [:]
        return ["layer": row["kCGWindowLayer"] ?? -1, "frame": ["X", "Y", "Width", "Height"].map { box[$0] ?? -1 }]
    }
    print(String(data: try! JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), encoding: .utf8)!)
default: print("unknown")
}
