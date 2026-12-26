import AppKit
import CoreGraphics

setbuf(stdout, nil)
let args = CommandLine.arguments
guard args.count == 3, let limit = Double(args[2]) else { exit(2) }
let stop = args[1]
let asks: Set<String> = ["UserNotificationCenter", "CoreServicesUIAgent", "universalAccessAuthWarn", "SecurityAgent", "coreautha", "Problem Reporter"]
let until = Date().addingTimeInterval(limit)
var before: Set<String> = []
var screenBefore = "on"
while Date() < until, !FileManager.default.fileExists(atPath: stop) {
    let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    var now: Set<String> = []
    for one in all {
        let owner = one[kCGWindowOwnerName as String] as? String ?? "?"
        guard owner == "Recall" || asks.contains(owner), let number = one[kCGWindowNumber as String] as? Int else { continue }
        let box = CGRect(dictionaryRepresentation: (one[kCGWindowBounds as String] as? NSDictionary ?? [:]) as CFDictionary) ?? .zero
        now.insert("\(number) \(owner.replacingOccurrences(of: " ", with: "_")) \(Int(box.width))x\(Int(box.height)) layer \(one[kCGWindowLayer as String] as? Int ?? 0)")
    }
    let at = String(format: "%.2f", Date().timeIntervalSince1970)
    let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
    let saver = all.contains { ($0[kCGWindowOwnerName as String] as? String ?? "").hasPrefix("ScreenSaver") }
    let screen = CGDisplayIsAsleep(CGMainDisplayID()) != 0 ? "asleep" : session["CGSSessionScreenIsLocked"] as? Bool == true ? "locked" : saver ? "saver" : "on"
    if screen != screenBefore { print("\(at) SCREEN \(screen)") }
    screenBefore = screen
    for one in now.subtracting(before).sorted() { print("\(at) SHOWN \(one)") }
    for one in before.subtracting(now).sorted() { print("\(at) GONE \(one)") }
    before = now
    Thread.sleep(forTimeInterval: 0.1)
}
print(String(format: "%.2f END", Date().timeIntervalSince1970))
