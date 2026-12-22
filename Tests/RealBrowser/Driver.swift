import AppKit
import ApplicationServices
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
guard ProcessInfo.processInfo.environment["PERF_CLOUD_MAC"] == "1" else {
    print("This drives a browser. Run it only on a cloud Mac.")
    exit(3)
}
let words = CommandLine.arguments
guard words.count >= 4 else {
    print("Driver pages <folder> <port> | Driver drive <bundle id> <port> [steps]")
    exit(2)
}

enum Pages {
    static let buttons = [
        "menu", "suggest", "download", "ask", "sheet", "popup", "leave", "private", "tone",
    ]

    static func write(to folder: URL, port: String) throws {
        let safe = "http://127.0.0.1:\(port)"
        let left = "http://localhost:\(port)"
        func top(_ index: Int) -> Int { 10 + index * 40 }
        let style = "position:absolute;left:10px;width:180px;height:30px;font-size:14px;"
        let parts = [
            "<select style='\(style)left:300px;top:\(top(0))px'>"
                + (1...12).map { "<option>Choice \($0)</option>" }.joined() + "</select>",
            "<input list=l placeholder=City style='\(style)left:300px;top:\(top(1))px'><datalist id=l>"
                + ["Alder", "Aspen", "Ash", "Apple", "Acacia"].map { "<option value='\($0)'>" }
                .joined() + "</datalist>",
            "<a href='file.bin' download style='\(style)top:\(top(2))px;background:#ccc'>Get</a>",
            "<button style='\(style)top:\(top(3))px' "
                + "onclick='Notification.requestPermission()'>Ask</button>",
            "<button style='\(style)top:\(top(4))px' onclick='confirm(\"Go on?\")'>Sheet</button>",
            "<button style='\(style)top:\(top(5))px' onclick=\"window.open('\(safe)/new.html',"
                + "'','width=420,height=320,left=520,top=260')\">Pop-up</button>",
            "<button style='\(style)top:\(top(6))px' "
                + "onclick=\"location.href='\(left)/left.html'\">Leave</button>",
            "<button style='\(style)top:\(top(7))px' onclick=\"document.title='Private Browsing';"
                + "document.body.style.background='#ff00ff'\">Private</button>",
            "<button style='\(style)top:\(top(8))px' onclick=\"const a=new AudioContext(),"
                + "o=a.createOscillator(),g=a.createGain();g.gain.value=0.02;"
                + "o.frequency.value=330;o.connect(g).connect(a.destination);"
                + "o.start();o.stop(a.currentTime+20);o.onended=()=>a.close()\">Tone</button>",
        ]
        func page(_ title: String, _ color: String, _ inside: String) -> String {
            "<!doctype html><meta charset=utf-8><title>\(title)</title>"
                + "<body style='margin:0;height:100vh;background:\(color)'>\(inside)"
                + "<p id=t style='position:absolute;left:10px;bottom:4px;width:180px'></p>"
                + "<script>let n=0;setInterval(()=>{t.textContent='Line '+(++n)},200)</script>"
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in [
            "index.html": page("Generated notes", "#285aa0", parts.joined()),
            "second.html": page("Second notes", "#00ff00", ""),
            "new.html": page("New window", "#00ff00", ""),
            "left.html": page("Left out", "#ff00ff", ""),
            "file.bin": String(repeating: "made up ", count: 4_000),
        ] {
            try text.write(
                to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8
            )
        }
    }
}

struct Listed: Hashable {
    var id: UInt32
    var layer: Int
    var frame: String
    var title: String
}

final class Driver {
    let bundleID: String
    let port: String
    let app: NSRunningApplication
    let element: AXUIElement
    var seen: Set<Listed> = []

    init?(bundleID: String, port: String) {
        self.bundleID = bundleID
        self.port = port
        guard
            let found = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .first
        else { return nil }
        app = found
        element = AXUIElementCreateApplication(found.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 2)
        AXUIElementSetAttributeValue(
            element, "AXManualAccessibility" as CFString, kCFBooleanTrue
        )
    }

    func value(_ node: AXUIElement, _ name: String) -> CFTypeRef? {
        var found: CFTypeRef?
        return AXUIElementCopyAttributeValue(node, name as CFString, &found) == .success
            ? found : nil
    }

    func windows() -> [AXUIElement] { value(element, kAXWindowsAttribute) as? [AXUIElement] ?? [] }

    func front() -> AXUIElement? {
        guard let found = value(element, kAXFocusedWindowAttribute) else { return windows().first }
        return unsafeBitCast(found, to: AXUIElement.self)
    }

    func frame(_ node: AXUIElement) -> CGRect? {
        guard let place = value(node, kAXPositionAttribute),
            let extent = value(node, kAXSizeAttribute)
        else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(unsafeBitCast(place, to: AXValue.self), .cgPoint, &origin)
        AXValueGetValue(unsafeBitCast(extent, to: AXValue.self), .cgSize, &size)
        return CGRect(origin: origin, size: size)
    }

    func move(_ window: AXUIElement, to place: CGRect) {
        var origin = place.origin
        var size = place.size
        if let value = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
        }
        if let value = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
        }
    }

    func webArea(in window: AXUIElement) -> CGRect? {
        var queue = [window]
        var looked = 0
        while !queue.isEmpty, looked < 1_500 {
            let node = queue.removeFirst()
            looked += 1
            if value(node, kAXRoleAttribute) as? String == "AXWebArea" { return frame(node) }
            queue += value(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        guard bundleID == "com.google.Chrome", let place = frame(window) else { return nil }
        return CGRect(
            x: place.minX, y: place.minY + 88, width: place.width, height: place.height - 88
        )
    }

    func pause(_ seconds: Double) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            look()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    func click(_ point: CGPoint, right: Bool = false) {
        let kinds: [CGEventType] =
            right
            ? [.mouseMoved, .rightMouseDown, .rightMouseUp]
            : [.mouseMoved, .leftMouseDown, .leftMouseUp]
        for kind in kinds {
            CGEvent(
                mouseEventSource: nil, mouseType: kind, mouseCursorPosition: point,
                mouseButton: right ? .right : .left
            )?.post(tap: .cghidEventTap)
            usleep(60_000)
        }
    }

    func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
            usleep(40_000)
        }
    }

    func type(_ text: String) {
        for letter in text {
            let units = Array(String(letter).utf16)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                event?.flags = []
                event?.keyboardSetUnicodeString(
                    stringLength: units.count, unicodeString: units
                )
                event?.post(tap: .cghidEventTap)
                usleep(30_000)
            }
        }
    }

    func press(_ name: String) -> Bool {
        guard let index = Pages.buttons.firstIndex(of: name), let window = front(),
            let area = webArea(in: window)
        else { return false }
        click(CGPoint(x: area.minX + (index < 2 ? 390 : 100), y: area.minY + CGFloat(25 + index * 40)))
        return true
    }

    func go(_ address: String) {
        key(37, .maskCommand)
        pause(0.4)
        type(address)
        key(36)
        pause(2)
    }

    func listed() -> Set<Listed> {
        let all =
            CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
            ?? []
        return Set(
            all.compactMap { window in
                guard (window[kCGWindowOwnerPID as String] as? Int32) == app.processIdentifier,
                    let id = window[kCGWindowNumber as String] as? UInt32,
                    let bounds = window[kCGWindowBounds as String] as? [String: Double]
                else { return nil }
                let place = ["X", "Y", "Width", "Height"].map { String(Int(bounds[$0] ?? 0)) }
                return Listed(
                    id: id, layer: window[kCGWindowLayer as String] as? Int ?? 0,
                    frame: place.joined(separator: ","),
                    title: window[kCGWindowName as String] as? String ?? ""
                )
            }
        )
    }

    func look() {
        let now = listed()
        let time = String(format: "%.2f", Date().timeIntervalSince1970)
        for window in now.subtracting(seen).sorted(by: { $0.id < $1.id }) {
            print(
                "WINDOW \(time) \(window.id) layer \(window.layer) at \(window.frame) "
                    + "title \(window.title.prefix(40))"
            )
        }
        let open = Set(now.map(\.id))
        for id in Set(seen.map(\.id)).subtracting(open).sorted() { print("GONE \(time) \(id)") }
        seen = now
    }

    func step(_ name: String, _ work: () -> Bool) {
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
            app.activate()
            pause(0.5)
        }
        print("STEP \(String(format: "%.2f", Date().timeIntervalSince1970)) \(name)")
        mark("step-" + name.replacingOccurrences(of: " ", with: "-"))
        let done = work()
        let front =
            NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
        print("DONE \(name) \(done ? "ok" : "NOT DONE") windows \(windows().count) front \(front)")
    }

    func home() -> Bool {
        guard let window = front() else { return false }
        move(window, to: CGRect(x: 40, y: 50, width: 980, height: 640))
        go("http://127.0.0.1:\(port)/index.html")
        return webArea(in: window) != nil
    }

    func pressed(_ name: String, hold: Double = 4) -> Bool {
        let before = Set(listed().map(\.id))
        guard press(name) else { return false }
        pause(hold)
        let added = Set(listed().map(\.id)).subtracting(before).count
        print("ADDED \(name) \(added) windows")
        return true
    }

    func mark(_ name: String) {
        guard let path = ProcessInfo.processInfo.environment["PERF_MARKS"] else { return }
        let line = "\(name) \(Date().timeIntervalSince1970)\n"
        let old = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        try? (old + line).write(toFile: path, atomically: true, encoding: .utf8)
    }

    func closeFront() {
        key(13, .maskCommand)
        pause(1)
    }

    func run(_ wanted: [String]) {
        let steps: [(String, () -> Bool)] = [
            ("home", home),
            ("menu", { defer { self.key(53); self.pause(1) }; return self.pressed("menu") }),
            (
                "context menu",
                {
                    guard let window = self.front(), let area = self.webArea(in: window) else {
                        return false
                    }
                    self.click(CGPoint(x: area.midX, y: area.midY), right: true)
                    self.pause(4)
                    self.key(53)
                    self.pause(1)
                    return true
                }
            ),
            (
                "address suggestions",
                {
                    self.key(37, .maskCommand)
                    self.pause(0.4)
                    self.type("127.0")
                    self.pause(4)
                    self.key(53)
                    self.key(53)
                    self.pause(1)
                    return true
                }
            ),
            (
                "form suggestions",
                {
                    guard self.press("suggest") else { return false }
                    self.pause(0.5)
                    self.type("A")
                    self.pause(4)
                    self.key(53)
                    self.pause(1)
                    return true
                }
            ),
            (
                "permission question",
                { defer { self.key(53); self.pause(1) }; return self.pressed("ask") }
            ),
            ("home again", home),
            ("sheet", { defer { self.key(53); self.pause(1) }; return self.pressed("sheet") }),
            (
                "print sheet",
                {
                    self.key(35, .maskCommand)
                    self.pause(5)
                    self.key(53)
                    self.pause(1.5)
                    return true
                }
            ),
            (
                "download",
                {
                    let done = self.pressed("download")
                    self.key(36)
                    self.pause(4)
                    self.key(53)
                    self.pause(1)
                    return done
                }
            ),
            ("home before windows", home),
            (
                "new window",
                {
                    let before = self.windows().count
                    let done = self.pressed("popup", hold: 8)
                    let more = self.windows().count > before
                    if more { self.closeFront() }
                    return done && more
                }
            ),
            (
                "several windows",
                {
                    let before = self.windows().count
                    self.key(45, .maskCommand)
                    self.pause(1.5)
                    guard self.windows().count > before, let window = self.front() else {
                        return false
                    }
                    self.move(window, to: CGRect(x: 420, y: 120, width: 760, height: 560))
                    self.go("http://127.0.0.1:\(self.port)/second.html")
                    self.pause(5)
                    self.closeFront()
                    return true
                }
            ),
            (
                "full screen",
                {
                    self.key(3, [.maskCommand, .maskControl])
                    self.pause(6)
                    self.key(3, [.maskCommand, .maskControl])
                    self.pause(3)
                    return true
                }
            ),
            (
                "other display",
                {
                    guard let window = self.front(), NSScreen.screens.count > 1,
                        let main = NSScreen.screens.first,
                        let other = NSScreen.screens.dropFirst().first
                    else { return false }
                    let top = main.frame.maxY - other.frame.maxY
                    self.move(
                        window,
                        to: CGRect(
                            x: other.frame.minX + 40, y: top + 50, width: 900, height: 600
                        )
                    )
                    self.pause(6)
                    let there = self.frame(window)?.minX ?? 0
                    let before = self.windows().count
                    if self.press("popup") {
                        self.pause(0.6)
                        if self.windows().count > before, let new = self.front() {
                            self.move(
                                new,
                                to: CGRect(
                                    x: other.frame.minX + 500, y: top + 200, width: 420,
                                    height: 320
                                )
                            )
                            self.pause(9)
                            print("SECOND DISPLAY window at \(self.frame(new)?.minX ?? 0)")
                            self.closeFront()
                        }
                    }
                    self.move(window, to: CGRect(x: 40, y: 50, width: 980, height: 640))
                    self.pause(3)
                    return abs(there - other.frame.minX - 40) < 60
                }
            ),
            ("home before tone", home),
            (
                "tone",
                {
                    guard self.bundleID == "com.google.Chrome" else { return true }
                    self.pause(12)
                    self.mark("quiet")
                    self.pause(20)
                    guard self.press("tone") else { return false }
                    self.mark("tone")
                    self.pause(20)
                    self.mark("after")
                    self.pause(12)
                    self.mark("end")
                    return true
                }
            ),
            ("home before repeats", home),
            (
                "new windows",
                {
                    var made = 0
                    for _ in 0..<10 {
                        let before = self.windows().count
                        guard self.pressed("popup", hold: 8) else { return false }
                        if self.windows().count > before {
                            made += 1
                            self.closeFront()
                        }
                        self.pause(1.5)
                    }
                    print("MADE \(made) of 10 new windows")
                    return made == 10
                }
            ),
            ("home before leaving", home),
            ("excluded site", { self.pressed("leave", hold: 6) }),
            ("home before private", home),
            ("turns private", { self.pressed("private", hold: 6) }),
            ("home last", home),
            (
                "private window",
                {
                    let before = self.windows().count
                    self.key(45, [.maskCommand, .maskShift])
                    self.pause(2)
                    guard self.windows().count > before else { return false }
                    self.go("http://127.0.0.1:\(self.port)/left.html")
                    self.pause(4)
                    self.closeFront()
                    return true
                }
            ),
        ]
        look()
        for (name, work) in steps where wanted.isEmpty || wanted.contains(name) {
            step(name, work)
        }
    }
}

let port = words[3]
if words[1] == "pages" {
    try Pages.write(to: URL(fileURLWithPath: words[2]), port: port)
    print("PAGES written")
    exit(0)
}
print(
    "MAY read windows \(AXIsProcessTrusted()) post events \(CGPreflightPostEventAccess()) "
        + "displays \(NSScreen.screens.map { NSStringFromRect($0.frame) })"
)
guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else { exit(4) }
guard let driver = Driver(bundleID: words[2], port: port) else {
    print("NOT RUNNING \(words[2])")
    exit(5)
}
for _ in 0..<40 where driver.front() == nil { driver.pause(0.5) }
driver.run(words.dropFirst(4).map { $0.replacingOccurrences(of: "-", with: " ") })
