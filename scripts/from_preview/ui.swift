import AppKit
import ApplicationServices
import AVFoundation
let a = CommandLine.arguments
func attr(_ e: AXUIElement, _ n: String) -> CFTypeRef? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, n as CFString, &v) == .success ? v : nil }
func str(_ e: AXUIElement, _ n: String) -> String { (attr(e, n) as? String) ?? "" }
func all(_ root: AXUIElement) -> [AXUIElement] {
    var q = (attr(root, "AXWindows") as? [AXUIElement]) ?? [], i = 0
    while i < q.count, i < 1500 { q += (attr(q[i], "AXChildren") as? [AXUIElement]) ?? []; i += 1 }
    return q
}
func say(_ e: AXUIElement) -> String { ["AXRole", "AXTitle", "AXDescription", "AXValue"].map { str(e, $0) }.filter { !$0.isEmpty }.joined(separator: "~") }
switch a[1] {
case "trust":
    print("AX", AXIsProcessTrusted(), "SCREEN", CGPreflightScreenCaptureAccess(), "MIC", AVCaptureDevice.authorizationStatus(for: .audio).rawValue)
case "type":
    let fields = all(AXUIElementCreateApplication(Int32(a[2])!)).filter { ["AXTextField", "AXSearchField"].contains(str($0, "AXRole")) }
    print("FIELDS", fields.count, fields.first.map { AXUIElementSetAttributeValue($0, "AXValue" as CFString, a[3] as CFString).rawValue } ?? -99)
case "menu":
    let app = AXUIElementCreateApplication(Int32(a[2])!)
    AXUIElementSetMessagingTimeout(app, 1)
    guard let bar = attr(app, "AXExtrasMenuBar"), let item = (attr(bar as! AXUIElement, "AXChildren") as? [AXUIElement])?.first else { print("NOMENU"); break }
    AXUIElementSetMessagingTimeout(item, 1)
    _ = AXUIElementPerformAction(item, "AXPress" as CFString); usleep(700_000)
    let menus = (attr(item, "AXChildren") as? [AXUIElement]) ?? []
    for m in menus { print("  MENU", ((attr(m, "AXChildren") as? [AXUIElement]) ?? []).prefix(6).map { str($0, "AXTitle") }.filter { !$0.isEmpty }); _ = AXUIElementPerformAction(m, "AXCancel" as CFString) }
case "tree":
    for e in all(AXUIElementCreateApplication(Int32(a[2])!)) { let s = say(e); if s.contains("~") { print("  ", s.prefix(170)) } }
case "press":
    let hits = all(AXUIElementCreateApplication(Int32(a[2])!)).filter { str($0, "AXRole") == "AXButton" && (str($0, "AXTitle") == a[3] || str($0, "AXDescription") == a[3]) }
    print("PRESS", a[3], hits.count, hits.first.map { AXUIElementPerformAction($0, "AXPress" as CFString).rawValue } ?? -99)
case "close":
    let window = ((attr(AXUIElementCreateApplication(Int32(a[2])!), "AXWindows") as? [AXUIElement]) ?? []).first
    let button = window.flatMap { attr($0, "AXCloseButton") }
    print("CLOSE", window.map { str($0, "AXTitle") } ?? "no window", button.map { AXUIElementPerformAction($0 as! AXUIElement, "AXPress" as CFString).rawValue } ?? -99)
case "shot", "pick":
    let app = AXUIElementCreateApplication(Int32(a[2])!)
    guard let bar = attr(app, "AXExtrasMenuBar"), let item = (attr(bar as! AXUIElement, "AXChildren") as? [AXUIElement])?.first else { print("NOMENU"); break }
    AXUIElementSetMessagingTimeout(item, 1)
    _ = AXUIElementPerformAction(item, "AXPress" as CFString); usleep(900_000)
    guard let menu = (attr(item, "AXChildren") as? [AXUIElement])?.first else { print("NO OPEN MENU"); break }
    let lines = (attr(menu, "AXChildren") as? [AXUIElement]) ?? []
    print("  MENU", lines.map { str($0, "AXTitle") }.filter { !$0.isEmpty }.prefix(9))
    if a[1] == "shot" {
        var point = CGPoint.zero, size = CGSize.zero
        if let v = attr(menu, "AXPosition") { AXValueGetValue(v as! AXValue, .cgPoint, &point) }
        if let v = attr(menu, "AXSize") { AXValueGetValue(v as! AXValue, .cgSize, &size) }
        let task = Process(); task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-R", "\(Int(point.x) - 6),\(Int(point.y) - 4),\(Int(size.width) + 12),\(Int(size.height) + 8)", a[3]]
        try? task.run(); task.waitUntilExit()
        _ = AXUIElementPerformAction(menu, "AXCancel" as CFString)
    } else if let hit = lines.first(where: { str($0, "AXTitle") == a[3] }) {
        print("PICK", a[3], AXUIElementPerformAction(hit, "AXPress" as CFString).rawValue)
    } else { print("PICK none"); _ = AXUIElementPerformAction(menu, "AXCancel" as CFString) }
case "windows":
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in list { print("  WIN", w["kCGWindowOwnerName"] ?? "?", w["kCGWindowName"] ?? "", w["kCGWindowLayer"] ?? 0) }
default: break
}
