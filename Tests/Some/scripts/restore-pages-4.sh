#!/bin/bash
set -u -o pipefail
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "Only on a GitHub Mac: this restarts the Dock."; exit 2; }
out=$(mktemp -d "$RUNNER_TEMP/restore-pages.XXXXXX")
test_file=$PWD/Tests/RecallAppTests/RestorePagePicturesTests.swift
[ -e "$test_file" ] && { echo "The test file is already there."; exit 2; }
trap 'rm -f "$test_file"' EXIT
cat > "$out/hand.swift" <<'HAND'
import AppKit
import ApplicationServices

let words = CommandLine.arguments
func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var found: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &found) == .success ? found : nil
}
func text(_ element: AXUIElement, _ name: String) -> String { value(element, name) as? String ?? "" }
func frame(_ element: AXUIElement) -> [Double] {
    var point = CGPoint.zero
    var size = CGSize.zero
    if let found = value(element, "AXPosition"), CFGetTypeID(found) == AXValueGetTypeID() {
        AXValueGetValue(found as! AXValue, .cgPoint, &point)
    }
    if let found = value(element, "AXSize"), CFGetTypeID(found) == AXValueGetTypeID() {
        AXValueGetValue(found as! AXValue, .cgSize, &size)
    }
    return [point.x, point.y, size.width, size.height].map(Double.init)
}
func press(_ code: CGKeyCode) {
    for isDown in [true, false] {
        CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: isDown)?.post(tap: .cghidEventTap)
        usleep(60_000)
    }
}
switch words[1] {
case "trust":
    print("Accessibility \(AXIsProcessTrusted()), pictures \(CGPreflightScreenCaptureAccess())")
case "modes":
    let all = CGDisplayCopyAllDisplayModes(CGMainDisplayID(), [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary) as? [CGDisplayMode] ?? []
    print("Screens \(NSScreen.screens.map { "\($0.frame)" }), sizes \(Set(all.map { "\($0.width)x\($0.height)" }).sorted())")
case "read":
    let app = AXUIElementCreateApplication(Int32(words[2])!)
    AXUIElementSetMessagingTimeout(app, 5)
    var waiting = value(app, "AXWindows") as? [AXUIElement] ?? []
    var inArea = waiting.map { _ in false }
    var rows: [[String: Any]] = []
    var index = 0
    while index < waiting.count, index < 800 {
        let element = waiting[index]
        rows.append([
            "role": text(element, "AXRole"), "title": text(element, "AXTitle"),
            "name": text(element, "AXDescription"), "value": text(element, "AXValue"),
            "frame": frame(element), "isInArea": inArea[index],
        ])
        let children = value(element, "AXChildren") as? [AXUIElement] ?? []
        waiting += children
        inArea += children.map { _ in inArea[index] || text(element, "AXRole") == "AXScrollArea" }
        index += 1
    }
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: rows))
case "return": press(36)
case "escape": press(53)
case "click":
    let place = CGPoint(x: Double(words[2])!, y: Double(words[3])!)
    for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: place, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        usleep(150_000)
    }
case "wheel":
    let place = CGPoint(x: Double(words[2])!, y: Double(words[3])!)
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: place, mouseButton: .left)?
        .post(tap: .cghidEventTap)
    usleep(200_000)
    for _ in 0..<20 {
        let turn = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(words[4])!, wheel2: 0, wheel3: 0)
        turn?.location = place
        turn?.post(tap: .cghidEventTap)
        usleep(30_000)
    }
default: exit(64)
}
HAND
cat > "$test_file" <<'TEST'
import AppKit
import RecallKit
import SwiftUI
import Testing

@testable import RecallApp
@testable import RecallStorage

private struct Seen: Decodable, Sendable {
    var role: String
    var title: String
    var name: String
    var value: String
    var frame: [Double]
    var isInArea: Bool

    var rect: CGRect { CGRect(x: frame[0], y: frame[1], width: frame[2], height: frame[3]) }
    var words: String { value.isEmpty ? (title.isEmpty ? name : title) : value }
}

private struct NoConnection: Error, CustomStringConvertible {
    let description = "Google Drive can’t be reached."
}

@MainActor private final class Page {
    static let folder = ProcessInfo.processInfo.environment["PAGE_OUT"] ?? "/nowhere"
    static var ran = 0
    static var failed = 0

    let screen: String
    let name: String
    let shown = FullBackupWindow()
    var isClosed = false

    init(_ screen: String, _ name: String) {
        self.screen = screen
        self.name = name
    }

    var window: NSWindow? { NSApp.windows.first { $0 is RecoveryCodeWindow && $0.isVisible } }

    static let steps: FileHandle? = {
        let size = ProcessInfo.processInfo.environment["PAGE_SIZE"] ?? "none"
        let file = folder + "/" + size + "-steps.txt"
        FileManager.default.createFile(atPath: file, contents: nil)
        return FileHandle(forWritingAtPath: file)
    }()

    static func say(_ line: String) {
        print(line)
        fflush(stdout)
        try? steps?.write(contentsOf: Data((line + "\n").utf8))
    }

    func check(_ isRight: Bool, _ what: String) {
        Self.ran += 1
        if !isRight { Self.failed += 1 }
        Self.say("\(isRight ? "ok  " : "RED ") \(screen) \(name): \(what)")
    }

    private static func handleEvents(for seconds: TimeInterval) {
        let end = Date(timeIntervalSinceNow: seconds)
        while end.timeIntervalSinceNow > 0 {
            if let event = NSApp.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
            NSApp.updateWindows()
        }
    }

    static func live(_ seconds: TimeInterval) async {
        let end = Date(timeIntervalSinceNow: seconds)
        while end.timeIntervalSinceNow > 0 {
            handleEvents(for: 0.02)
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @discardableResult
    static func run(_ program: String, _ words: [String]) async -> Data {
        let result = Task.detached { () -> Data in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: program)
            process.arguments = words
            let output = Pipe()
            process.standardOutput = output
            guard (try? process.run()) != nil else { return Data() }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return data
        }
        let watch = Watch()
        Task { @MainActor in
            _ = await result.value
            watch.isDone = true
        }
        while !watch.isDone { await live(0.05) }
        return await result.value
    }

    private final class Watch { var isDone = false }

    static func hand(_ words: String...) async -> Data { await run(folder + "/hand", words) }

    func read() async -> [Seen] {
        let data = await Self.hand("read", "\(ProcessInfo.processInfo.processIdentifier)")
        return (try? JSONDecoder().decode([Seen].self, from: data)) ?? []
    }

    func picture(_ part: String) async {
        await Self.run("/usr/sbin/screencapture", ["-x", "\(Self.folder)/\(screen)-\(name)-\(part).png"])
    }

    func open<Content: View>(_ title: String, _ content: (@escaping () -> Void) -> Content) async {
        shown.show(
            title: title,
            mayClose: { true },
            onClose: { [weak self] in self?.isClosed = true },
            content: content
        )
        Self.say("     step: opened \(name)")
        window?.sharingType = .readOnly
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        await Self.live(1)
    }

    func look(_ part: String, buttons: [String], texts: [String] = []) async {
        await Self.live(1)
        await picture(part)
        guard let window, let place = window.screen, let first = NSScreen.screens.first else {
            return check(false, "\(part): there is a window on a screen")
        }
        let room = place.visibleFrame
        Self.say("     \(part): window \(window.frame), room \(room)")
        check(room.insetBy(dx: -1, dy: -1).contains(window.frame), "\(part): the window is all on the screen")
        let flipped = CGRect(
            x: room.minX,
            y: first.frame.height - room.maxY,
            width: room.width,
            height: room.height
        ).insetBy(dx: -1, dy: -1)
        var seen = await read()
        for title in buttons {
            let button = seen.first { $0.role == "AXButton" && $0.words == title }
            check(
                button.map { $0.rect.height > 0 && flipped.contains($0.rect) } == true,
                "\(part): the button \(title) is on the screen, \(button?.frame ?? [])"
            )
        }
        let all = seen.filter { $0.role == "AXStaticText" }.map(\.value).joined(separator: "\n")
        for text in texts { check(all.contains(text), "\(part): the page has \"\(text.prefix(60))\"") }
        guard let area = seen.first(where: { $0.role == "AXScrollArea" })?.rect else {
            for text in seen where text.role == "AXStaticText" && !text.value.isEmpty {
                check(flipped.contains(text.rect), "\(part): on the screen, \"\(text.value.prefix(60))\"")
            }
            return
        }
        func inside(_ seen: [Seen]) -> [Seen] {
            seen.filter { $0.role == "AXStaticText" && $0.isInArea }
        }
        for text in seen where text.role == "AXStaticText" && !text.isInArea && !text.value.isEmpty {
            check(flipped.contains(text.rect), "\(part): on the screen, \"\(text.value.prefix(60))\"")
        }
        check(flipped.contains(area), "\(part): the text's area is on the screen, \(area)")
        check(!inside(seen).isEmpty, "\(part): there is text in the area")
        let top = inside(seen).map(\.rect.minY).min() ?? -1
        check(top >= area.minY - 1, "\(part): the text starts at its top")
        let bottom = inside(seen).map(\.rect.maxY).max() ?? .infinity
        guard bottom > area.maxY + 1 else {
            return check(true, "\(part): all text shows without scrolling")
        }
        Self.say("     \(part): \(Int(bottom - area.maxY)) points of text are below")
        _ = await Self.hand("wheel", "\(area.midX)", "\(area.midY)", "-60")
        await Self.live(1.5)
        seen = await read()
        let end = inside(seen).map(\.rect.maxY).max() ?? .infinity
        check(end <= area.maxY + 1, "\(part): the wheel scrolls to the end of the text")
        await picture(part + "-end")
        _ = await Self.hand("wheel", "\(area.midX)", "\(area.midY)", "60")
        await Self.live(1.5)
    }

    func field(_ part: String) async {
        guard let room = window?.screen?.visibleFrame, let first = NSScreen.screens.first else {
            return check(false, "\(part): there is a window for the field")
        }
        let top = first.frame.height - room.maxY
        let place = CGRect(x: room.minX, y: top, width: room.width, height: room.height)
        let field = await read().first { $0.role == "AXTextField" }
        check(
            field.map { $0.rect.height > 0 && place.contains($0.rect) } == true,
            "\(part): the field is on the screen, \(field?.frame ?? [])"
        )
    }

    func click(_ title: String) async {
        guard let button = await read().first(where: { $0.role == "AXButton" && $0.words == title })
        else { return check(false, "there is a button \(title) to click") }
        _ = await Self.hand("click", "\(button.rect.midX)", "\(button.rect.midY)")
        await Self.live(1)
    }

    func key(_ name: String) async {
        check(
            NSApp.isActive && window?.isKeyWindow == true,
            "the window takes keys before \(name)"
        )
        _ = await Self.hand(name)
        await Self.live(1.5)
    }

    func close() async {
        window?.close()
        await Self.live(0.5)
    }
}

@MainActor private func restore(
    _ screen: String,
    _ name: String,
    _ restored: RestoredHistory,
    missing: Int = 0,
    older: String? = nil,
    fails: Bool = false,
    ends: @MainActor (Page, FullRestoreModel, @MainActor () -> Int) async -> Void
) async {
    let page = Page(screen, name)
    let code = RecoveryCode()
    var turnedOn = 0
    let model = FullRestoreModel(
        signIn: {},
        restore: { _, _ in restored },
        countNotPlaying: { missing },
        keepBackingUp: { _ in
            if fails { throw NoConnection() }
            turnedOn += 1
        },
        settings: { RestoreSettings(olderArchive: older) },
        accountName: { "sample@example.com" }
    )
    await page.open("Restore") { FullRestoreView(model: model, onClose: $0) }
    await model.connect()
    await Page.live(0.7)
    model.typed = code.text
    await Page.live(0.3)
    await model.useCode()
    if fails { await model.backUp() }
    var texts = [
        RestoreText.result(restored),
        RestoreText.recordings(restored, notPlaying: missing),
        RestoreText.oldMacsBackup,
        Words.backUpToo,
    ]
    if let older { texts.append(older) }
    await page.look("result", buttons: ["Done", "Back Up This Mac"], texts: texts)
    if fails {
        let words = await page.read().map(\.value).joined()
        page.check(words.contains("the backup is off"), "the page says why the backup is off")
    }
    await ends(page, model) { turnedOn }
    await page.close()
}

@MainActor private func leaves(_ screen: String, by way: String) async {
    let page = Page(screen, "leave-by-\(way)")
    let model = FullBackupSetup(
        hasOlderBackup: true,
        isRestored: true,
        signIn: {},
        turnOn: { _ in },
        copyCode: { _ in true },
        accountName: { "sample@example.com" }
    )
    await page.open("Back Up Everything") { FullBackupSetupView(model: model, onClose: $0) }
    await model.connect()
    await Page.live(1)
    page.check(!page.isClosed && model.step == .code, "the code page is open")
    if way == "escape" { await page.key("escape") } else { await page.click("Cancel") }
    page.check(page.isClosed, "\(way) closes the code page")
    await page.close()
}

@MainActor private func turnOn(_ screen: String) async {
    let page = Page(screen, "turn-on")
    var fails = true
    let model = FullBackupSetup(
        hasOlderBackup: true,
        isRestored: true,
        signIn: {},
        turnOn: { _ in if fails { throw URLError(.timedOut) } },
        copyCode: { _ in true },
        accountName: { "sample@example.com" }
    )
    await page.open("Back Up Everything") { FullBackupSetupView(model: model, onClose: $0) }
    await page.look("connect", buttons: ["Cancel", "Connect Google Drive"])
    await model.connect()
    await page.look("code", buttons: ["Copy", "Cancel"])
    await page.field("code")
    model.copy()
    let end = String(model.code.text.suffix(4))
    model.typed = end.first == "2" ? "3333" : "2222"
    await page.look("wrong", buttons: ["Copied", "Show Code", "Cancel"])
    await page.field("wrong")
    model.typed = end
    await Page.live(0.5)
    page.check(model.step == .code && model.problem != nil, "a backup that can't start says so")
    await page.look("failed", buttons: ["Copied", "Cancel"], texts: ["The backup is still off"])
    await page.field("failed")
    fails = false
    model.typed = end
    await Page.live(0.5)
    page.check(model.step == .done, "the right end of the code starts the backup")
    await page.look("done", buttons: ["Done"])
    await page.key("return")
    page.check(page.isClosed, "Return closes the last page")
    await page.close()
}

@MainActor @Test func restorePagePictures() async throws {
    Page.say("     step: the test has started")
    let wanted = ProcessInfo.processInfo.environment["PAGE_SIZE"] ?? ""
    let sides = wanted.split(separator: "x").compactMap { Int($0) }
    try #require(sides.count == 2)
    KeptMainLoop.keep()
    for _ in 0..<2_000 where !KeptMainLoop.isKept {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(KeptMainLoop.isKept)
    Page.say("     step: the main loop is kept")
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.regular)
    NSApp.finishLaunching()
    await Page.live(0.5)
    Page.say("     step: finished launching, events are handled")
    let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
    let modes =
        CGDisplayCopyAllDisplayModes(CGMainDisplayID(), options) as? [CGDisplayMode] ?? []
    func distance(_ mode: CGDisplayMode) -> Int {
        abs(mode.width - sides[0]) + abs(mode.height - sides[1])
    }
    let mode = modes.filter { $0.width >= 1000 && $0.height >= 500 }
        .min { (distance($0), -$0.pixelWidth) < (distance($1), -$1.pixelWidth) }
    if let mode { CGDisplaySetDisplayMode(CGMainDisplayID(), mode, nil) }
    Page.say("     step: asked for the screen size")
    await Page.live(4)
    let size = NSScreen.screens.first?.frame.size ?? .zero
    Page.say("     screen \(size), room \(NSScreen.screens.first?.visibleFrame ?? .zero)")
    let screen = "\(Int(size.width))x\(Int(size.height))"
    let start = Page(screen, "screen")
    start.check(mode.map { screen == "\($0.width)x\($0.height)" } == true, "the screen took the size")
    if screen != wanted { Page.say("     asked for \(wanted), this is the nearest it has") }

    let day = Date(timeIntervalSince1970: 1_798_166_000)
    let usual = RestoredHistory(madeAt: day, bytes: 1)
    var longest = usual
    longest.damagedBackups = 1
    longest.clipsWithoutWords = 12
    await restore(screen, "usual", usual) { page, model, turnedOn in
        await page.key("return")
        page.check(turnedOn() == 1 && model.step == .backingUp, "Return turns the backup on")
        guard model.step == .backingUp else { return }
        await page.look("after", buttons: ["Done"], texts: Words.after)
        await page.key("return")
        page.check(page.isClosed, "Return closes the last page")
    }
    await restore(screen, "longest", longest, missing: 12, older: RestoreText.olderArchiveText) {
        page, _, turnedOn in
        await page.key("escape")
        page.check(page.isClosed && turnedOn() == 0, "Escape closes it and turns nothing on")
    }
    await restore(
        screen,
        "failed",
        longest,
        missing: 12,
        older: RestoreText.olderArchiveText,
        fails: true
    ) { _, _, _ in }
    await turnOn(screen)
    await leaves(screen, by: "escape")
    await leaves(screen, by: "cancel")
    Page.say("COUNTED \(Page.ran) \(Page.failed)")
}
TEST
cat >> "$test_file" <<'WORDS'

private enum Words {
    static let backUpToo = RestoreText.backUpToo(isFromDrive: true)
    static let after = [RestoreText.backingUp(isFromDrive: true)]
}
WORDS
cat > "$out/runner.py" <<'RUNNER'
import os, signal, subprocess, sys, time

limit, log, words = int(sys.argv[1]), sys.argv[2], sys.argv[3:]


def below(root):
    rows = subprocess.run(["/bin/ps", "-axo", "pid=,ppid=,command="], capture_output=True, text=True).stdout
    children, names = {}, {}
    for row in rows.splitlines():
        pid, parent, name = row.split(None, 2)
        children.setdefault(int(parent), []).append(int(pid))
        names[int(pid)] = name
    found, waiting = [], [root]
    while waiting:
        pid = waiting.pop()
        found.append(pid)
        waiting += children.get(pid, [])
    return [(pid, names.get(pid, "?")) for pid in found]


with open(log, "wb") as output:
    process = subprocess.Popen(words, stdin=subprocess.DEVNULL, stdout=output, stderr=subprocess.STDOUT)
    try:
        code = process.wait(timeout=limit)
        code = 128 - code if code < 0 else code
    except subprocess.TimeoutExpired:
        code = 124
        started = below(process.pid)
        print(f"     still running after {limit} s:", flush=True)
        for pid, name in started:
            print(f"     {pid} {name[:150]}", flush=True)
        for pid, name in started:
            if "testing-helper" in name or "xctest" in name:
                sample = subprocess.run(["/usr/bin/sample", str(pid), "2", "-mayDie"], capture_output=True, text=True)
                print("\n".join("     " + row[:180] for row in sample.stdout.splitlines()[:70]), flush=True)
        for pid, _ in started:
            try:
                os.kill(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
        process.wait()
        time.sleep(1)
sys.exit(code)
RUNNER
xcrun swiftc -swift-version 5 -O "$out/hand.swift" -o "$out/hand" || exit 1
echo "macOS $(sw_vers -productVersion)"; "$out/hand" trust; "$out/hand" modes
limited() { /usr/bin/python3 -I "$out/runner.py" "$@"; }
flags=(-Xswiftc -enable-incremental-file-hashing --disable-index-store -debug-info-format none)
limited 900 "$out/build.log" swift build --build-tests "${flags[@]}" \
  || { grep -E 'error:' "$out/build.log" | sort -u | head -20; tail -5 "$out/build.log"; exit 1; }
ran=0; failed=0
dock() {
  if [ "$1" = low ]; then
    defaults write com.apple.dock persistent-apps -array
    defaults write com.apple.dock tilesize -int 118
  else
    defaults delete com.apple.dock persistent-apps; defaults delete com.apple.dock tilesize
  fi
  killall Dock; sleep 5
}
for size in ${*:-1024x576 1024x768 1600x900 1280x720-low}; do
  echo "== $size"
  case $size in *-low) dock low ;; esac
  export PAGE_OUT="$out" PAGE_SIZE="${size%-low}"
  limited 240 "$out/$size.log" swift test --skip-build "${flags[@]}" --no-parallel \
    --filter '^RecallAppTests\.restorePagePictures'
  code=$?
  steps="$out/${size%-low}-steps.txt"; touch "$steps"
  grep -vE '^COUNTED ' "$steps"; grep -E '^✘|error:' "$out/$size.log"
  counted=$(sed -n 's/^COUNTED \([0-9]*\) \([0-9]*\)$/\1 \2/p' "$steps" | tail -1)
  if [ -n "$counted" ] && [ $code = 0 ]; then
    ran=$((ran + ${counted% *})); failed=$((failed + ${counted#* }))
  else
    echo "RED $size didn't finish, code $code"; tail -15 "$out/$size.log"; ran=$((ran + 1)); failed=$((failed + 1))
  fi
  case $size in *-low)
    dock usual
    room=$(sed -n 's/^     screen .*, room (.*, .*, .*, \([0-9]*\)\.[0-9]*)$/\1/p' "$steps" | tail -1)
    ran=$((ran + 1))
    if [ "${room:-0}" -ge 535 ] && [ "$room" -le 560 ]; then
      echo "ok   $size: the page has the room of 1024x640, $room points"
    else
      echo "RED  $size: the page should have about 549 points of room, it has ${room:-none}"; failed=$((failed + 1))
    fi ;;
  esac
done
cd "$out" || exit 1
for picture in *.png; do
  [ -s "$picture" ] || continue
  sips -s format jpeg -s formatOptions 65 "$picture" --out "${picture%.png}.jpg" > /dev/null 2>&1 || continue
  file="${picture%.png}.jpg"
  echo "PICTURE $file $(shasum -a 256 "$file" | cut -d' ' -f1)"
  /usr/bin/base64 -b 1000 -i "$file"
  echo "PICTURE END"
done
rm -f "$test_file"
echo "CHECKS: $ran ran, $failed failed"
[ "$failed" = 0 ]
