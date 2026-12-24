import AppKit
import ApplicationServices

setvbuf(stdout, nil, _IOLBF, 0)
guard ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true", ProcessInfo.processInfo.environment["RUNNER_ENVIRONMENT"] == "github-hosted" else { print("Only for GitHub's own Macs"); exit(2) }
let settings = ProcessInfo.processInfo.environment
let volume = settings["FILM_VOLUME"] ?? "Recall"
let folder = settings["FILM_DIR"] ?? "/tmp"
let mode = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "film"
let installed = "/Applications/Recall.app"

func event(_ kind: String, _ text: String = "") {
    print("EVT\t\(String(format: "%.2f", Date().timeIntervalSince1970))\t\(kind)\t\(text)")
}
func say(_ text: String) { print("LOG\t\(text)") }

func attribute(_ e: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(e, name as CFString, &value) == .success ? value : nil
}
func element(_ e: AXUIElement, _ name: String) -> AXUIElement? {
    guard let v = attribute(e, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    return unsafeBitCast(v, to: AXUIElement.self)
}
func kids(_ e: AXUIElement, _ name: String = "AXChildren") -> [AXUIElement] { attribute(e, name) as? [AXUIElement] ?? [] }
func role(_ e: AXUIElement) -> String { attribute(e, "AXRole") as? String ?? "?" }
func identifier(_ e: AXUIElement) -> String { attribute(e, "AXIdentifier") as? String ?? "" }
func words(_ e: AXUIElement) -> [String] {
    ["AXTitle", "AXDescription", "AXValue", "AXLabel"].compactMap { attribute(e, $0) as? String }.filter { !$0.isEmpty }
}
func frame(_ e: AXUIElement) -> CGRect? {
    guard let p = attribute(e, "AXPosition"), let s = attribute(e, "AXSize") else { return nil }
    var point = CGPoint.zero, size = CGSize.zero
    AXValueGetValue(p as! AXValue, .cgPoint, &point); AXValueGetValue(s as! AXValue, .cgSize, &size)
    return size.width > 0 && size.height > 0 ? CGRect(origin: point, size: size) : nil
}
func collect(_ roots: [AXUIElement], _ yes: (AXUIElement) -> Bool) -> [AXUIElement] {
    var queue = roots, i = 0, hits: [AXUIElement] = []
    let end = Date().addingTimeInterval(4)
    while i < queue.count, i < 4000, Date() < end {
        if yes(queue[i]) { hits.append(queue[i]) }
        queue += kids(queue[i]); i += 1
    }
    return hits
}
func app(_ pid: pid_t) -> AXUIElement {
    let e = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(e, 3)
    return e
}
func windows(_ pid: pid_t) -> [AXUIElement] { kids(app(pid), "AXWindows") }
func running(_ bundle: String) -> NSRunningApplication? {
    NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first { !$0.isTerminated }
}
func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
@discardableResult func wait(_ limit: Double, _ done: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(limit)
    while Date() < end { if done() { return true }; spin(0.25) }
    return done()
}
func patient(_ text: String, _ limit: Double, _ done: () -> Bool) -> Bool {
    event("wait", text); let ok = wait(limit, done); event("go"); return ok
}
@discardableResult func tool(_ path: String, _ args: [String]) -> Int32 {
    let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
    p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return -1 }
    let end = Date().addingTimeInterval(60)
    while p.isRunning, Date() < end { spin(0.05) }
    if p.isRunning { p.terminate(); return -2 }
    return p.terminationStatus
}
func picture(_ name: String) { tool("/usr/sbin/screencapture", ["-x", "\(folder)/pics/\(name).png"]) }

var pointer = CGPoint(x: 640, y: 560)
func post(_ type: CGEventType, _ at: CGPoint, clicks: Int64 = 1) {
    let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: at, mouseButton: .left)
    e?.flags = []
    e?.setIntegerValueField(.mouseEventClickState, value: clicks)
    e?.post(tap: .cghidEventTap)
}
func glide(_ to: CGPoint, _ seconds: Double = 0.7, _ type: CGEventType = .mouseMoved) {
    let from = pointer, steps = max(6, Int(seconds * 40))
    for i in 1...steps {
        let t = Double(i) / Double(steps), k = t * t * (3 - 2 * t)
        pointer = CGPoint(x: from.x + (to.x - from.x) * k, y: from.y + (to.y - from.y) * k)
        post(type, pointer); spin(seconds / Double(steps))
    }
}
func click(_ at: CGPoint, times: Int = 1) {
    glide(at); spin(0.35)
    for n in 1...times { post(.leftMouseDown, at, clicks: Int64(n)); spin(0.07); post(.leftMouseUp, at, clicks: Int64(n)); spin(0.09) }
}
func drag(_ from: CGPoint, _ to: CGPoint) {
    glide(from); spin(0.4)
    post(.leftMouseDown, from); spin(0.35)
    glide(CGPoint(x: from.x + 12, y: from.y - 6), 0.3, .leftMouseDragged)
    glide(to, 1.6, .leftMouseDragged); spin(0.8)
    post(.leftMouseDragged, to); spin(0.1)
    post(.leftMouseUp, to); spin(0.4)
}
func center(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }
@discardableResult func press(_ e: AXUIElement) -> Bool {
    guard let f = frame(e) else { return AXUIElementPerformAction(e, "AXPress" as CFString) == .success }
    click(center(f)); return true
}
struct Pane { let owner: String, pid: pid_t, title: String, layer: Int, frame: CGRect }
func panes() -> [Pane] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.compactMap { w in
        guard let b = w["kCGWindowBounds"] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b), let pid = w["kCGWindowOwnerPID"] as? pid_t else { return nil }
        let program = NSRunningApplication(processIdentifier: pid)?.executableURL?.lastPathComponent
        return Pane(owner: program ?? w["kCGWindowOwnerName"] as? String ?? "?", pid: pid, title: w["kCGWindowName"] as? String ?? "", layer: w["kCGWindowLayer"] as? Int ?? 0, frame: r)
    }
}
func buttons(_ pid: pid_t, _ yes: (String) -> Bool) -> [AXUIElement] {
    collect(windows(pid)) { role($0) == "AXButton" && words($0).contains(where: yes) }
}
func finderItem(_ names: [String], in title: String) -> CGRect? {
    guard let pid = running("com.apple.finder")?.processIdentifier else { return nil }
    let place = windows(pid).filter { words($0).contains { $0.hasPrefix(title) } }
    let hits = collect(place) { e in words(e).contains { names.contains($0) } || names.contains(attribute(e, "AXFilename") as? String ?? "") }
    let best = hits.first { role($0) == "AXImage" } ?? hits.first { ["AXTextField", "AXStaticText", "AXCell", "AXGroup"].contains(role($0)) }
    return best.flatMap(frame)
}
func finderWindow(_ title: String) -> CGRect? {
    guard let pid = running("com.apple.finder")?.processIdentifier else { return nil }
    return windows(pid).first { words($0).contains { $0.hasPrefix(title) } }.flatMap(frame)
}
let id = "io.github.harsha0912.recall", asking = "UserNotificationCenter"
let service = CommandLine.arguments[2], master = CommandLine.arguments[1]
func ours() -> NSRunningApplication? { running(id) }
func ordinary() -> [Pane] { panes().filter { $0.layer == 0 && $0.frame.width > 150 && $0.frame.height > 100 } }
func front() -> String { NSWorkspace.shared.frontmostApplication.map { $0.localizedName ?? $0.bundleIdentifier ?? "?" } ?? "none" }
func order() -> String { ordinary().prefix(5).map { "\($0.owner):\($0.title.prefix(20))" }.joined(separator: " > ") }
func covers(_ upper: CGRect, _ lower: CGRect) -> Int { let i = upper.intersection(lower); return i.isNull ? 0 : Int(100 * i.width * i.height / (lower.width * lower.height)) }
func state() -> String {
    let all = ordinary()
    guard let i = all.firstIndex(where: { $0.owner == "RecallApp" }) else { return "active app \(front()); no Recall window; \(order())" }
    let above = all[..<i].map { "\($0.owner) covers \(covers($0.frame, all[i].frame))%" }
    return "active app \(front()); Recall window \(i == 0 ? "ON TOP" : "BEHIND \(above)"); order \(order())"
}
func watch(_ name: String, from began: Date, until limit: Double, marks: [Double]) {
    var last = "", left = marks
    while Date().timeIntervalSince(began) < limit {
        let now = Date().timeIntervalSince(began), s = state()
        if s != last { say("\(name) +\(String(format: "%.1f", now)) s changed: \(s)"); last = s }
        if let next = left.first, now >= next { left.removeFirst(); say("MARK \(name) \(Int(next)) s: \(s)"); picture("\(name)-\(Int(next))s") }
        spin(0.1)
    }
}
func freshCopy() {
    if let a = ours() { a.forceTerminate(); wait(5) { ours() == nil } }
    for p in ["Library/Application Support/Recall", "Library/Caches/\(id)", "Library/Preferences/\(id).plist", "Library/Saved Application State/\(id).savedState"] { try? FileManager.default.removeItem(atPath: NSHomeDirectory() + "/" + p) }
    tool("/usr/bin/defaults", ["delete", id])
    for _ in 0..<6 { if tool("/usr/bin/security", ["delete-generic-password", "-s", service]) != 0 { break } }
    try? FileManager.default.removeItem(atPath: installed)
    say("copied again: \(tool("/usr/bin/ditto", [master, installed]) == 0)")
    spin(2)
}
func tidy() {
    for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular && a.bundleIdentifier != "com.apple.finder" { say("closing \(a.localizedName ?? "?")"); a.terminate() }
    spin(1.5)
}
tidy()
var top = 0, done = 0
for n in 1...5 {
    freshCopy(); tidy()
    tool("/usr/bin/open", ["-R", installed]); wait(12) { finderItem(["Recall.app", "Recall"], in: "Applications") != nil }; spin(2.5)
    guard let icon = finderItem(["Recall.app", "Recall"], in: "Applications") else { say("TRY \(n) Recall's icon not found; \(order())"); picture("try\(n)-no-icon"); continue }
    say("TRY \(n) before: active app \(front()); \(order())")
    click(center(icon), times: 2); let clicked = Date()
    guard wait(45, { ordinary().contains { $0.owner == "RecallApp" } }) else { say("TRY \(n) no window; other \(panes().filter { $0.layer != 25 && $0.layer != 24 }.map { "\($0.owner):\($0.title)" })"); picture("try\(n)-no-window"); continue }
    let came = Date(); say("TRY \(n) window \(String(format: "%.1f", came.timeIntervalSince(clicked))) s after the double-click")
    watch("try\(n)", from: came, until: 6, marks: [0, 1, 3, 5])
    done += 1; if ordinary().first?.owner == "RecallApp" { top += 1 }
    say("TRY \(n) RESULT \(state())")
}
say("SUM window on top after 6 s in \(top) of \(done)")

if let r = ours(), let w = windows(r.processIdentifier).first, let f = frame(w) {
    click(CGPoint(x: f.midX, y: f.minY + 14)); spin(1.5); say("EXTRA after a click on Recall's title bar: \(state())")
    if let b = collect([w], { role($0) == "AXButton" && words($0).contains { $0.hasPrefix("Microphone: ") } }).first, let at = frame(b) {
        click(center(at)); let asked = wait(12) { panes().contains { $0.owner == asking } }; spin(2); say("EXTRA microphone question came \(asked): \(state())"); picture("extra-question")
        if asked, let q = panes().first(where: { $0.owner == asking }), let yes = buttons(q.pid, { $0 == "Allow" || $0 == "OK" }).first, let spot = frame(yes) {
            click(center(spot)); let answered = Date(); say("EXTRA answered"); watch("extra", from: answered, until: 6, marks: [1, 3, 5]); say("EXTRA RESULT \(state())")
        }
    } else { say("EXTRA no microphone button") }
}
