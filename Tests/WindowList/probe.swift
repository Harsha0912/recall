import AppKit
import ApplicationServices
import ScreenCaptureKit

setbuf(stdout, nil)
let args = CommandLine.arguments
guard ProcessInfo.processInfo.environment["RECALL_CLOUD_JOB"] == "1", args.count > 1 else {
    print("Only for cloud Macs. Nothing was opened.")
    exit(3)
}

@_silgen_name("_AXUIElementGetWindow")
func windowNumber(_ element: AXUIElement, _ number: UnsafeMutablePointer<UInt32>) -> AXError

let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
func symbol<T>(_ name: String, _ type: T.Type) -> T? {
    dlsym(skyLight, name).map { unsafeBitCast($0, to: type) }
}
typealias Connection = @convention(c) () -> Int32
typealias Spaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
typealias Ordered = @convention(c) (Int32, UInt32, UnsafeMutablePointer<UInt8>) -> Int32
let connection = symbol("SLSMainConnectionID", Connection.self)?() ?? 0
let spacesOf = symbol("SLSCopySpacesForWindows", Spaces.self)
let orderedIn = symbol("SLSWindowIsOrderedIn", Ordered.self)

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func accessibilityWindows(_ pid: Int32) -> [UInt32: AXUIElement]? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 1)
    guard let windows = attribute(app, "AXWindows") as? [AXUIElement] else { return nil }
    var found: [UInt32: AXUIElement] = [:]
    for window in windows {
        var number: UInt32 = 0
        if windowNumber(window, &number) == .success { found[number] = window }
    }
    return found
}

func frame(_ element: AXUIElement) -> CGRect? {
    var origin = CGPoint.zero
    var size = CGSize.zero
    guard let a = attribute(element, "AXPosition"), let b = attribute(element, "AXSize"),
        AXValueGetValue(a as! AXValue, .cgPoint, &origin), AXValueGetValue(b as! AXValue, .cgSize, &size)
    else { return nil }
    return CGRect(origin: origin, size: size)
}

func near(_ one: CGRect, _ other: CGRect) -> Bool {
    abs(one.minX - other.minX) <= 2 && abs(one.minY - other.minY) <= 2
        && abs(one.width - other.width) <= 2 && abs(one.height - other.height) <= 2
}

func captureTitles() async -> [UInt32: String]? {
    guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else { return nil }
    return Dictionary(content.windows.map { ($0.windowID, $0.title ?? "") }, uniquingKeysWith: { first, _ in first })
}

func facts(_ pids: Set<Int32>) async -> [[String: Any]] {
    let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
    let capture = await captureTitles()
    let everySpace = await MainActor.run {
        Set((NSWindow.windowNumbers(options: [.allApplications, .allSpaces]) ?? []).map { $0.uint32Value })
    }
    var listed: [Int32: [UInt32: AXUIElement]?] = [:]
    return list.compactMap { entry in
        guard let pid = entry["kCGWindowOwnerPID"] as? Int32, pids.contains(pid),
            let number = entry["kCGWindowNumber"] as? UInt32
        else { return nil }
        let bounds = entry["kCGWindowBounds"] as? [String: Double] ?? [:]
        let mine = listed[pid] ?? accessibilityWindows(pid)
        listed[pid] = mine
        var order: UInt8 = 0
        let asked = orderedIn?(connection, number, &order)
        let spaces = spacesOf?(connection, 7, [NSNumber(value: number)] as CFArray)?.takeRetainedValue() as? [NSNumber]
        let element = mine?[number]
        let title = capture?[number] ?? entry["kCGWindowName"] as? String ?? ""
        let place = CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
        let others = (mine ?? [:]).values
        let sameTitle = others.contains { !title.isEmpty && (attribute($0, "AXTitle") as? String ?? "").hasPrefix(title) }
        let samePlace = others.contains { frame($0).map { near($0, place) } ?? false }
        return [
            "id": number, "pid": pid, "width": Int(bounds["Width"] ?? 0), "height": Int(bounds["Height"] ?? 0),
            "layer": entry["kCGWindowLayer"] as? Int ?? 0, "alpha": entry["kCGWindowAlpha"] as? Double ?? 1,
            "onScreen": entry["kCGWindowIsOnscreen"] as? Bool ?? false,
            "title": title,
            "accessibilityTitle": element.map { attribute($0, "AXTitle") as? String ?? "" } ?? "",
            "sameTitle": sameTitle ? "yes" : "no", "samePlace": samePlace ? "yes" : "no",
            "document": element.map { (attribute($0, "AXDocument") as? String).map { $0.isEmpty ? "empty" : "yes" } ?? "none" } ?? "unknown",
            "subrole": element.flatMap { attribute($0, "AXSubrole") as? String } ?? "",
            "fullScreen": element.flatMap { attribute($0, "AXFullScreen") as? Bool }.map { $0 ? "yes" : "no" } ?? "unknown",
            "captureLists": capture.map { $0[number] != nil ? "yes" : "no" } ?? "failed",
            "accessibilityLists": mine == nil ? "failed" : element == nil ? "no" : "yes",
            "minimized": element.flatMap { attribute($0, "AXMinimized") as? Bool }.map { $0 ? "yes" : "no" } ?? "unknown",
            "publicAllSpaces": everySpace.contains(number) ? "yes" : "no",
            "spaces": spaces.map { "\($0.count)" } ?? "failed",
            "orderedIn": asked == 0 ? (order != 0 ? "yes" : "no") : "failed",
        ]
    }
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
func isFront(_ pid: Int32) -> Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }
func focused(_ pid: Int32) -> AXUIElement? {
    attribute(AXUIElementCreateApplication(pid), "AXFocusedWindow").map { $0 as! AXUIElement }
}
let pid = args.count > 2 ? Int32(args[2]) ?? 0 : 0

switch args[1] {
case "access":
    print(AXIsProcessTrusted(), CGPreflightScreenCaptureAccess(), CGPreflightPostEventAccess())
case "watch":
    let list = URL(fileURLWithPath: args[2])
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task.detached {
        while true {
            let pids = Set(((try? String(contentsOf: list, encoding: .utf8)) ?? "").split(whereSeparator: \.isWhitespace).compactMap { Int32($0) })
            if !pids.isEmpty {
                let line: [String: Any] = ["at": Date().timeIntervalSince1970, "windows": await facts(pids)]
                if let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]), let text = String(data: data, encoding: .utf8) { print(text) }
            }
            try? await Task.sleep(for: .milliseconds(700))
        }
    }
    app.run()
case "stage":
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 420, height: 260), styleMask: [.titled], backing: .buffered, defer: false)
    window.title = "Desk"
    window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
    app.run()
case "front":
    NSRunningApplication(processIdentifier: pid)?.activate()
    usleep(700_000)
    print(isFront(pid))
case "hide":
    print(NSRunningApplication(processIdentifier: pid)?.hide() ?? false)
case "unhide":
    print(NSRunningApplication(processIdentifier: pid)?.unhide() ?? false)
case "title":
    print(isFront(pid), "|", focused(pid).map { attribute($0, "AXTitle") as? String ?? "" } ?? "none")
case "key":
    guard isFront(pid) else { print(false); exit(0) }
    var flags: CGEventFlags = args[4].contains("command") ? .maskCommand : []
    if args[4].contains("shift") { flags.insert(.maskShift) }
    key(CGKeyCode(args[3]) ?? 53, flags)
    print(true)
case "go":
    guard isFront(pid) else { print(false); exit(0) }
    key(37, .maskCommand)
    usleep(400_000)
    write(args[3])
    key(36, [])
    print(true)
case "write":
    guard isFront(pid) else { print(false); exit(0) }
    for (index, part) in args[3...].enumerated() {
        if index > 0 { key(48, []); usleep(400_000) }
        write(part)
    }
    print(true)
case "set":
    guard let window = focused(pid) else { print("no window"); exit(0) }
    print(AXUIElementSetAttributeValue(window, args[3] as CFString, args[4] == "true" ? kCFBooleanTrue : kCFBooleanFalse).rawValue)
case "minimize":
    let windows = (accessibilityWindows(pid) ?? [:]).values
    print(windows.filter { AXUIElementSetAttributeValue($0, "AXMinimized" as CFString, args[3] == "true" ? kCFBooleanTrue : kCFBooleanFalse) == .success }.count)
default: print("unknown")
}
