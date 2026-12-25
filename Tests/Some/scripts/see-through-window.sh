#!/bin/bash
# Can words under a see-through window be read in a picture of the screen?
# "memory" only draws in memory: no windows, no settings.
set -u
mode=${1:-all}
if [ "$mode" != memory ] && [ "${GITHUB_ACTIONS:-}" != true ]; then
  echo "The window part only runs on a GitHub Mac"; echo "CHECKS: 1 ran, 1 failed"; exit 1
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat > "$work/main.swift" <<'SWIFT'
import AppKit
import Vision

setvbuf(stdout, nil, _IOLBF, 0)
let sizes: [(points: CGFloat, word: String)] = [(13, "lantern"), (18, "orchard"), (28, "harvest")]
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let onlyMemory = CommandLine.arguments.last == "memory"
var last: [String] = []
var ran = 0
var failed = 0

func check(_ name: String, _ isRight: Bool) {
    ran += 1
    if !isRight { failed += 1 }
    print("\(isRight ? "ok  " : "RED ") \(name)")
}

struct Word { var text: String; var box: CGRect }

// Places from the top left corner
func words(in size: CGSize) -> [Word] {
    var all: [Word] = []
    var y: CGFloat = 12
    var row = 0
    while y < size.height - 40 {
        let (points, text) = sizes[row % sizes.count]
        let font = NSFont.systemFont(ofSize: points)
        let width = (text as NSString).size(withAttributes: [.font: font]).width
        for x in stride(from: CGFloat(14), to: size.width - 160, by: 160) {
            all.append(Word(text: text, box: CGRect(x: x, y: y, width: width, height: points * 1.2)))
        }
        y += 44
        row += 1
    }
    return all
}

func drawWords(in size: CGSize) {
    NSColor.white.setFill()
    CGRect(origin: .zero, size: size).fill()
    for word in words(in: size) {
        let points = sizes.first { $0.word == word.text }!.points
        (word.text as NSString).draw(
            at: CGPoint(x: word.box.minX, y: size.height - word.box.minY - points * 1.2),
            withAttributes: [.font: NSFont.systemFont(ofSize: points), .foregroundColor: NSColor.black]
        )
    }
}

final class Page: NSView {
    override func draw(_ dirtyRect: NSRect) { drawWords(in: bounds.size) }
}

func gray(_ image: CGImage) -> CGImage {
    let context = CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return context.makeImage()!
}

func read(_ image: CGImage, _ way: CGImagePropertyOrientation = .up) -> [String] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    try? VNImageRequestHandler(cgImage: gray(image), orientation: way).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string.lowercased() }
}

func count(_ word: String, in lines: [String]) -> Int {
    lines.reduce(0) { $0 + $1.components(separatedBy: word).count - 1 }
}

// found and expected for each size
func tell(_ name: String, _ image: CGImage, page: CGSize, area: CGRect) -> [Int] {
    let lines = read(image)
    let turned = read(image, .down)
    last = lines
    let there = words(in: page).filter { area.contains($0.box) }
    let found = sizes.map { count($0.word, in: lines) }
    let parts = zip(sizes, found).map { size, number in
        "\(Int(size.points)) pt \(number) of \(there.filter { $0.text == size.word }.count)"
    }
    print("RESULT \(name): \(parts.joined(separator: ", "))")
    print("       \(lines.count) lines read: \(lines.joined(separator: " | ").prefix(240))")
    let again = sizes.map { "\(Int($0.points)) pt \(count($0.word, in: turned))" }
    print("       if the picture counts as upside down: \(again.joined(separator: ", ")), \(turned.count) lines")
    // Words only count as hidden if neither way finds them
    return zip(sizes, found).map { max($1, count($0.word, in: turned)) }
}

// 1. Drawn in memory
let memoryPage = CGSize(width: 1_024, height: 700)
func inMemory(_ cover: NSColor?) -> CGImage {
    let image = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 1_024, pixelsHigh: 700, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    drawWords(in: memoryPage)
    if let cover {
        cover.setFill()
        CGRect(origin: .zero, size: memoryPage).fill(using: .sourceOver)
    }
    NSGraphicsContext.restoreGraphicsState()
    return image.cgImage!
}
let wholePage = CGRect(origin: .zero, size: memoryPage)
for opacity in [0, 0.5, 0.7, 0.85, 0.9, 0.95, 1] as [CGFloat] {
    let drawn = inMemory(opacity == 0 ? nil : NSColor(white: 0, alpha: opacity))
    let found = tell(
        "drawn, black at \(Int(opacity * 100))%, no blur", drawn, page: memoryPage, area: wholePage)
    if opacity == 0 { check("drawn words are read without a cover", found.allSatisfy { $0 >= 10 }) }
    if opacity == 1 { check("drawn words are gone under solid black", found.allSatisfy { $0 == 0 }) }
}
func finish() -> Never {
    print("CHECKS: \(ran) ran, \(failed) failed")
    exit(failed == 0 ? 0 : 1)
}
if onlyMemory { finish() }

// 2. Real windows
func wait(_ seconds: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }

@discardableResult
func run(_ path: String, _ arguments: String...) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    guard (try? process.run()) != nil else { return -1 }
    process.waitUntilExit()
    return process.terminationStatus
}

struct Listed { var id: Int; var pid: Int32; var owner: String; var layer: Int; var frame: CGRect }

// Front to back
func listed() -> [Listed] {
    let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    return (all as? [[String: Any]] ?? []).compactMap { one in
        guard let id = one[kCGWindowNumber as String] as? Int,
            let pid = one[kCGWindowOwnerPID as String] as? Int32,
            let box = one[kCGWindowBounds as String] as? NSDictionary,
            let frame = CGRect(dictionaryRepresentation: box)
        else { return nil }
        return Listed(
            id: id, pid: pid, owner: one[kCGWindowOwnerName as String] as? String ?? "?",
            layer: one[kCGWindowLayer as String] as? Int ?? 0, frame: frame)
    }
}

func picture(of area: CGRect) -> CGImage? {
    let file = folder.appendingPathComponent("screen.png")
    try? FileManager.default.removeItem(at: file)
    guard run("/usr/sbin/screencapture", "-x", file.path) == 0,
        let source = CGImageSourceCreateWithURL(file as CFURL, nil),
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { return nil }
    let scale = CGFloat(image.width) / NSScreen.main!.frame.width
    return image.cropping(
        to: CGRect(
            x: area.minX * scale, y: area.minY * scale, width: area.width * scale,
            height: area.height * scale
        ).integral)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.finishLaunching()
let screen = NSScreen.main!
print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString), screen \(screen.frame.size)")
print("pictures allowed: \(CGPreflightScreenCaptureAccess())")
let isReduced = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
print("reduce transparency: \(isReduced)")

let place = screen.visibleFrame
// The same place, counted from the top left corner of the screen
let pageArea = CGRect(
    x: place.minX, y: screen.frame.height - place.maxY, width: place.width, height: place.height)
let page = NSWindow(contentRect: place, styleMask: .borderless, backing: .buffered, defer: false)
page.isReleasedWhenClosed = false
page.contentView = Page(frame: CGRect(origin: .zero, size: place.size))
page.orderFrontRegardless()
wait(2)

func look(_ name: String, at area: CGRect) -> [Int]? {
    let part = area.intersection(pageArea)
    guard !part.isNull, let image = picture(of: part) else {
        print("RESULT \(name): no picture")
        return nil
    }
    return tell(
        name, image, page: place.size,
        area: part.offsetBy(dx: -pageArea.minX, dy: -pageArea.minY))
}

let middle = pageArea.insetBy(dx: 100, dy: 100)
check(
    "words are read with nothing on top",
    look("nothing on top", at: middle).map { $0.allSatisfy { $0 >= 3 } } ?? false)

let clear = NSWindow(
    contentRect: CGRect(
        x: middle.minX, y: screen.frame.height - middle.maxY, width: middle.width,
        height: middle.height),
    styleMask: .borderless, backing: .buffered, defer: false)
clear.isReleasedWhenClosed = false
clear.isOpaque = false
clear.hasShadow = false
clear.backgroundColor = NSColor(white: 0, alpha: 0.9)
clear.orderFrontRegardless()
wait(2)
check(
    "this Mac draws see-through windows: large words are read under black at 90%",
    look("plain window, black at 90%", at: middle).map { $0[2] >= 1 } ?? false)
clear.orderOut(nil)
wait(1)

// 3. Terminal with its own profiles
let terminal = "com.apple.Terminal"
func running() -> [NSRunningApplication] {
    NSRunningApplication.runningApplications(withBundleIdentifier: terminal)
}
guard running().isEmpty else {
    print("Terminal already runs, so it isn't touched")
    check("Terminal wasn't open before", false)
    finish()
}

func color(_ white: CGFloat, _ opacity: CGFloat) -> Data {
    try! NSKeyedArchiver.archivedData(
        withRootObject: NSColor(calibratedWhite: white, alpha: opacity), requiringSecureCoding: false)
}

let profiles = "/System/Applications/Utilities/Terminal.app/Contents/Resources/Initial Settings/"
func profile(_ name: String) -> [String: Any]? {
    guard let data = FileManager.default.contents(atPath: profiles + name + ".terminal") else {
        return nil
    }
    return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
}

func opacity(of settings: [String: Any]) -> String {
    guard let data = settings["BackgroundColor"] as? Data,
        let color = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data)
    else { return "standard color" }
    return "\(Int((color.alphaComponent * 100).rounded()))%"
}

func open(_ name: String, _ settings: [String: Any]) -> [Int]? {
    var settings = settings
    settings["name"] = "Shown"
    settings["CommandString"] = "clear; echo marigold marigold"
    settings["RunCommandAsShell"] = false
    settings["columnCount"] = 90
    settings["rowCount"] = 26
    let domain: [String: Any] = [
        "Default Window Settings": "Shown", "Startup Window Settings": "Shown",
        "Window Settings": ["Shown": settings], "Shell": "/bin/bash",
        "ApplePersistenceIgnoreState": true,
        "NSQuitAlwaysKeepsWindows": false,
    ]
    let file = folder.appendingPathComponent("terminal.plist")
    let data = try! PropertyListSerialization.data(fromPropertyList: domain, format: .binary, options: 0)
    try! data.write(to: file)
    let label = "Terminal, \(name), \(opacity(of: settings)), blur \(settings["BackgroundBlur"] ?? 0)"
    guard run("/usr/bin/defaults", "import", terminal, file.path) == 0,
        run("/usr/bin/open", "-a", "Terminal") == 0
    else {
        check("\(label): opened", false)
        return nil
    }
    defer {
        running().forEach { $0.forceTerminate() }
        for _ in 0..<40 where !running().isEmpty { wait(0.25) }
        wait(1)
    }
    var windows: [Listed] = []
    for _ in 0..<60 {
        wait(0.5)
        let ids = running().map(\.processIdentifier)
        windows = listed().filter { ids.contains($0.pid) && $0.layer == 0 }
        if !windows.isEmpty { break }
    }
    wait(4)
    let all = listed()
    let ids = running().map(\.processIdentifier)
    windows = all.filter { ids.contains($0.pid) && $0.layer == 0 }
    let above = all.prefix { $0.id != page.windowNumber }
    print("above the words: \(above.map { "\($0.owner) layer \($0.layer) \($0.frame)" })")
    guard let window = windows.first, windows.count == 1, above.contains(where: { $0.id == window.id })
    else {
        print("Terminal windows: \(windows.count)")
        check("\(label): one window, over the words", false)
        return nil
    }
    let inner = CGRect(
        x: window.frame.minX + 4, y: window.frame.minY + 32, width: window.frame.width - 8,
        height: window.frame.height - 38)
    let found = look(label, at: inner)
    let own = count("marigold", in: last)
    print("       Terminal's own word: \(own) of 2")
    check("\(label): one window, over the words", true)
    if name == "solid" { check("a solid Terminal's own word is read", own >= 1) }
    return found
}

let backup = folder.appendingPathComponent("before.plist").path
let hadSettings = run("/usr/bin/defaults", "export", terminal, backup) == 0
if var solid = profile("Pro") {
    solid["BackgroundColor"] = color(0, 1)
    check(
        "nothing is read under a solid Terminal",
        open("solid", solid).map { $0.allSatisfy { $0 == 0 } } ?? false)
    for name in ["Clear Dark", "Clear Light", "Homebrew", "Pro", "Red Sands", "Silver Aerogel"] {
        guard let settings = profile(name) else {
            print("RESULT Terminal, \(name): this macOS doesn't have it")
            continue
        }
        _ = open(name, settings)
    }
    for level in [0.7, 0.5] as [CGFloat] {
        solid["BackgroundColor"] = color(0, level)
        _ = open("own choice", solid)
    }
} else {
    check("Terminal's own profiles are there", false)
}
if hadSettings { run("/usr/bin/defaults", "import", terminal, backup) }
finish()
SWIFT
if ! xcrun swiftc -swift-version 5 -O -o "$work/look" "$work/main.swift" 2> "$work/errors"; then
  grep error: "$work/errors"; echo "CHECKS: 1 ran, 1 failed"; exit 1
fi
perl -e 'alarm 900; exec @ARGV' "$work/look" "$work" "$mode" > "$work/out" 2>&1
code=$?
cat "$work/out"
if ! tail -1 "$work/out" | grep -q '^CHECKS: '; then
  echo "ended early with code $code"; echo "CHECKS: 1 ran, 1 failed"; exit 1
fi
exit "$code"
