import AppKit
let path = CommandLine.arguments[1]
guard let r = NSBitmapImageRep(data: try! Data(contentsOf: URL(fileURLWithPath: path))) else { print("no picture"); exit(1) }
var seen: [Int: Int] = [:], n = 0
let w = r.pixelsWide, h = r.pixelsHigh
for y in stride(from: h * 20 / 100, to: h * 85 / 100, by: 3) { for x in stride(from: w * 5 / 100, to: w * 95 / 100, by: 3) {
    guard let c = r.colorAt(x: x, y: y) else { continue }
    seen[(Int(c.redComponent * 31) << 10) | (Int(c.greenComponent * 31) << 5) | Int(c.blueComponent * 31), default: 0] += 1; n += 1
} }
let most = seen.values.max() ?? 0, share = 100 * most / max(1, n)
print("\(seen.count) colors, one color fills \(share)%: \(share >= 98 ? "BLANK" : "DRAWN")")
