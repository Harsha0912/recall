#!/usr/bin/python3
"""Records made-up apps with Recall's real app in Call Mode on a throwaway cloud Mac and measures which of them are in the saved clips.

Every made-up app speaks and adds one quiet, steady tone of its own, so a clip shows who is in it.
The test copy also notes which made-up apps are in macOS's list and in each sound filter. In half of the extra
rounds a separate recording of every app runs beside it, to show whether macOS delivers an app at all.
"""
import array, json, math, os, pathlib, plistlib, re, signal, subprocess, sys, time, wave

if os.environ.get("GITHUB_ACTIONS") != "true" or subprocess.run(["/usr/sbin/sysctl", "-n", "kern.hv_vmm_present"], capture_output=True, text=True).stdout.strip() != "1":
    sys.exit("Only for a throwaway cloud Mac.")

ROOT = pathlib.Path.cwd()
WORK = pathlib.Path(os.environ["RUNNER_TEMP"]) / "app-sound"
COMMIT = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
BUNDLE = "test.example.recall-sound"
APP, HELPER, DATA = WORK / "Recall.app", WORK / "helper", WORK / "data"
CLI = str(APP / "Contents/MacOS/recall")
ENV = dict(os.environ, RECALL_DATA_DIR=str(DATA), RECALL_MODELS_DIR=str(WORK / "models"), RECALL_KEYCHAIN_SERVICE="soundtest.recall", RECALL_VIDEO_SEGMENT_SECONDS="30")
HOOKS = dict(ENV, RECALL_TEST_HOOKS="1")
ROUNDS = 8
TONES = {"talk": 5000, "tray": 5700, "late": 6400}
TEXTS = {
    "talk": ("Samantha", "We put the lantern next to the harbor map before lunch. Somebody left a copper bicycle in the office. The blanket arrived today, but the window is still missing. Please draw a mountain beside the pencil on the second page."),
    "tray": ("Daniel", "The invoice says one violin and one hammer. The curtain hangs beside the mirror near the island. Somebody painted the wagon green, and the ladder leans on the engine. The pillow floats down the river."),
    "late": ("Karen", "A candle stands on the basket by the door. The dragon kite lost a feather over the garden. Please bring the guitar and the helmet on Friday. The kettle is older than the jacket, and the lemon is fresh."),
}
SWIFT = r'''
import AVFoundation
import AppKit
import ApplicationServices
import ScreenCaptureKit

setbuf(stdout, nil)
let args = CommandLine.arguments

func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var found: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &found) == .success ? found : nil
}

final class Speaker: NSObject, NSApplicationDelegate {
    let file: URL
    var shown: Bool
    var window: NSWindow?, player: AVAudioPlayer?, turns: DispatchSourceSignal?

    init(_ file: String, _ shown: Bool) {
        self.file = URL(fileURLWithPath: file)
        self.shown = shown
    }

    func show() {
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 420, height: 240), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Made-up app"
        window.orderFront(nil)
        self.window = window
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if shown { show() }
        signal(SIGUSR2, SIG_IGN)
        let turns = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
        turns.setEventHandler {
            if let window = self.window {
                window.close()
                self.window = nil
            } else {
                self.show()
            }
            print("WINDOW \(self.window != nil) PLAYING \(self.player?.isPlaying ?? false)")
        }
        turns.resume()
        self.turns = turns
        player = try? AVAudioPlayer(contentsOf: file)
        player?.numberOfLoops = -1
        print("PLAYS \(player?.play() ?? false) \(Bundle.main.bundleIdentifier ?? "none")")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1500) { exit(0) }
    }
}

final class Ear: NSObject, SCStreamOutput, SCStreamDelegate {
    var waiting: [Float] = [], head = 0.0, shift: Double?, stream: SCStream?

    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let setup = SCStreamConfiguration()
        setup.capturesAudio = true
        setup.sampleRate = 48_000
        setup.channelCount = 1
        setup.width = 2
        setup.height = 2
        setup.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        let filter = SCContentFilter(display: content.displays[0], excludingApplications: [], exceptingWindows: [])
        let stream = SCStream(filter: filter, configuration: setup, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: DispatchQueue(label: "ear"))
        try await stream.startCapture()
        self.stream = stream
        print("EAR LISTENS")
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        let told = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        try? sample.withAudioBufferList { list, _ in
            guard let data = list.first?.mData, let size = list.first?.mDataByteSize else { return }
            let offset = shift ?? Date().timeIntervalSince1970 - told
            shift = offset
            let from = told + offset
            if waiting.isEmpty || abs(head + Double(waiting.count) / 48_000 - from) > 0.05 {
                waiting = []
                head = from
            }
            waiting += UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: Int(size) / 4)
            while waiting.count >= 12_000 {
                let part = Array(waiting.prefix(12_000))
                waiting.removeFirst(12_000)
                let found = part.withUnsafeBufferPointer { piece in args.dropFirst(2).map { measured(piece, Double($0)!, 48_000) } }
                print("EAR \(String(format: "%.3f", head)) \(found.joined(separator: " "))")
                head += 0.25
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { print("EAR STOPPED \(error)") }
}

func measured(_ samples: UnsafeBufferPointer<Float>, _ hertz: Double, _ rate: Double) -> String {
    let level = power(samples, hertz, rate)
    let beside = [-72.0, -56, -40, -24, 24, 40, 56, 72].map { power(samples, hertz + $0, rate) }.sorted()
    return String(format: "%.1f/%.1f", level, level - (beside[3] + beside[4]) / 2)
}

func power(_ samples: UnsafeBufferPointer<Float>, _ hertz: Double, _ rate: Double) -> Double {
    let turn = 2 * Double.pi * hertz / rate, count = Double(samples.count)
    var real = 0.0, imaginary = 0.0
    for (index, sample) in samples.enumerated() {
        let shape = 0.5 - 0.5 * cos(2 * Double.pi * Double(index) / count)
        real += Double(sample) * shape * cos(turn * Double(index))
        imaginary += Double(sample) * shape * sin(turn * Double(index))
    }
    return 20 * log10(max(4 * (real * real + imaginary * imaginary).squareRoot() / count, 1e-9))
}

switch args[1] {
case "speak":
    UserDefaults.standard.set("NO", forKey: "NSTreatUnknownArgumentsAsOpen")
    let app = NSApplication.shared
    let speaker = Speaker(args[2], args[3] == "window")
    app.setActivationPolicy(speaker.shown ? .regular : .accessory)
    app.delegate = speaker
    withExtendedLifetime(speaker) { app.run() }
case "levels":
    let file = try! AVAudioFile(forReading: URL(fileURLWithPath: args[2]))
    let rate = file.processingFormat.sampleRate, piece = Int(rate / 4), step = Int(rate / 8)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try! file.read(into: buffer)
    var index = 0
    while index * step + piece <= Int(buffer.frameLength) {
        let samples = UnsafeBufferPointer(start: buffer.floatChannelData![0] + index * step, count: piece)
        let shown = args.dropFirst(3).map { measured(samples, Double($0)!, rate) }
        print("\(String(format: "%.3f", Double(index) / 8)) \(shown.joined(separator: " "))")
        index += 1
    }
case "ear":
    let ear = Ear()
    Task {
        do { try await ear.start() } catch { print("EAR FAILED \(error)") }
    }
    withExtendedLifetime(ear) { RunLoop.main.run() }
case "press":
    let app = AXUIElementCreateApplication(Int32(args[2])!)
    AXUIElementSetMessagingTimeout(app, 10)
    var queue = value(app, "AXWindows") as? [AXUIElement] ?? [], index = 0
    while index < queue.count, index < 1500 {
        let item = queue[index]
        if value(item, "AXRole") as? String == "AXButton", ["AXTitle", "AXDescription"].contains(where: { value(item, $0) as? String == args[3] }) {
            print("PRESSED \(AXUIElementPerformAction(item, "AXPress" as CFString).rawValue)")
            exit(0)
        }
        queue += value(item, "AXChildren") as? [AXUIElement] ?? []
        index += 1
    }
    print("NO BUTTON \(args[3])")
case "answer":
    for name in ["UserNotificationCenter", "universalAccessAuthWarn", "CoreServicesUIAgent"] {
        for asking in NSWorkspace.shared.runningApplications where asking.executableURL?.lastPathComponent == name {
            let app = AXUIElementCreateApplication(asking.processIdentifier)
            AXUIElementSetMessagingTimeout(app, 5)
            var queue = value(app, "AXWindows") as? [AXUIElement] ?? [], index = 0
            while index < queue.count, index < 400 {
                let item = queue[index]
                if value(item, "AXRole") as? String == "AXButton", let title = value(item, "AXTitle") as? String, title.hasPrefix("Allow") || title == "OK" {
                    var point = CGPoint.zero, size = CGSize.zero
                    if let place = value(item, "AXPosition") { AXValueGetValue(place as! AXValue, .cgPoint, &point) }
                    if let extent = value(item, "AXSize") { AXValueGetValue(extent as! AXValue, .cgSize, &size) }
                    let middle = CGPoint(x: point.x + size.width / 2, y: point.y + size.height / 2)
                    for kind in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
                        CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: middle, mouseButton: .left)?.post(tap: .cghidEventTap)
                        usleep(150_000)
                    }
                    sleep(2)
                    let stays = (value(app, "AXWindows") as? [AXUIElement] ?? []).isEmpty == false
                    if stays { AXUIElementPerformAction(item, "AXPress" as CFString) }
                    print("ANSWERED \(name) \(title)")
                    exit(0)
                }
                queue += value(item, "AXChildren") as? [AXUIElement] ?? []
                index += 1
            }
        }
    }
    print("NOTHING ASKED")
case "listed":
    Task {
        do {
            let apps = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false).applications
            print("LISTED \(apps.contains { $0.bundleIdentifier == args[2] })")
        } catch { print("LIST FAILED \(error)") }
        exit(0)
    }
    RunLoop.main.run()
case "chain":
    var current = Int32(args[2])!, chain: [Int32] = []
    while current > 1, chain.count < 16 {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(current, PROC_PIDTBSDINFO, 0, &info, size) == size else { break }
        current = Int32(bitPattern: info.pbi_ppid)
        chain.append(current)
    }
    print("CHAIN \(chain)")
case "access":
    print("ACCESS accessibility \(AXIsProcessTrusted()) screen \(CGPreflightScreenCaptureAccess())")
default: exit(2)
}
'''
NOTE = r'''
private let soundTestLock = NSLock()

private func soundTestNote(_ what: String, _ filter: SystemAudioFilter?, _ content: SCShareableContent?) {
    guard let folder = ProcessInfo.processInfo.environment["RECALL_DATA_DIR"] else { return }
    let text = filter.map { String(describing: $0) } ?? ""
    let numbers = Set(text.split { !$0.isNumber }.compactMap { Int32($0) })
    let made = (content?.applications ?? []).filter { $0.bundleIdentifier.hasPrefix("test.example.sound.") }
    let names = made.map { app in
        "\(app.bundleIdentifier.split(separator: ".").last ?? "")\(filter == nil ? "" : numbers.contains(app.processID) ? "+" : "-")"
    }
    let kind = text.split(separator: "(").first.map(String.init) ?? "-"
    let line = "\(Date().timeIntervalSince1970) \(what) \(kind) \(numbers.count) [\(names.sorted().joined(separator: " "))]\n"
    soundTestLock.withLock {
        let path = folder + "/sound-notes.log"
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        guard let file = FileHandle(forWritingAtPath: path) else { return }
        _ = try? file.seekToEnd()
        try? file.write(contentsOf: Data(line.utf8))
        try? file.close()
    }
}
'''
COMMAND = r'''import ArgumentParser
import Foundation
import RecallCore
import RecallKit
import RecallStorage

struct ClipsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "clips")

    @OptionGroup var data: DataOptions
    @Argument var from: Double
    @Argument var to: Double

    func run() throws {
        let directory = data.directory
        try TestHooksGate.check(directory)
        guard let database = try RecallDatabase.openExisting(in: directory) else {
            throw ValidationError("No history yet.")
        }
        for clip in try database.audioSegments.segments(
            from: Date(timeIntervalSince1970: from),
            to: Date(timeIntervalSince1970: to)
        ) {
            print(
                "CLIP \(clip.id ?? 0) \(clip.stream.rawValue) \(clip.startedAt.timeIntervalSince1970) "
                    + "\(clip.endedAt.timeIntervalSince1970)"
            )
        }
        print("CLIPS READ")
    }
}
'''
checks, started = [], time.time()


def say(*parts):
    print(*parts, flush=True)


def out(*args, limit=60, **more):
    try:
        done = subprocess.run(list(map(str, args)), stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=limit, **more)
        return (done.stdout + done.stderr).strip()
    except subprocess.TimeoutExpired:
        return "TIMED OUT"


def must(good, text):
    if not good:
        say("STOPPED:", text)
        say(f"CHECKS: {len(checks) + 1} ran, {sum(not each for each in checks) + 1} failed")
        sys.exit(1)


def check(good, name, *detail):
    checks.append(bool(good))
    say("ok    " if good else "FAILED", name, "|", *detail)


def until(limit, test, wait=0.5):
    end = time.time() + limit
    while time.time() < end:
        found = test()
        if found:
            return found
        time.sleep(wait)
    return test()


def build():
    WORK.mkdir(parents=True)
    source = WORK / "source"
    must(subprocess.run(["git", "clone", "-q", str(ROOT), str(source)]).returncode == 0, "no copy of the source")
    must(out("git", "-C", source, "rev-parse", "HEAD") == COMMIT, "the copy has another commit")
    for turn in range(3):
        if subprocess.run(["swift", "package", "resolve"], cwd=source, capture_output=True, timeout=600).returncode == 0:
            break
        time.sleep(30)

    def once(path, old, new):
        text = (source / path).read_text()
        must(text.count(old) == 1, f"{path} looks different")
        (source / path).write_text(text.replace(old, new))

    (source / "Sources/RecallCLI/ClipsCommand.swift").write_text(COMMAND)
    line = "    public func readKey(named name: KeyName) throws -> Data? {\n"
    once("Sources/RecallKeychain/KeychainKeyStore.swift", line, line + '        if service.hasPrefix("soundtest.") {\n            return Data((0..<32).map { UInt8(truncatingIfNeeded: $0 &+ name.rawValue.count) })\n        }\n')
    once("Sources/RecallCLI/DebugCommand.swift", "[SimulateCommand.self, RowsCommand.self]", "[SimulateCommand.self, RowsCommand.self, ClipsCommand.self]")
    capture = "Sources/RecallAudio/ScreenCaptureAudioSource.swift"
    once(capture, "        return content.applications.map {\n", '        soundTestNote("list", nil, content)\n        return content.applications.map {\n')
    once(capture, "        switch filter {\n        case .hearingNothing:\n            return (SCContentFilter(", '        soundTestNote("filter", filter, content)\n        switch filter {\n        case .hearingNothing:\n            return (SCContentFilter(')
    line = "        try await stream.updateContentFilter(contentFilter)\n"
    once(capture, line, line + '        soundTestNote("applied", filter, nil)\n')
    (source / capture).write_text((source / capture).read_text() + NOTE)
    began = time.time()
    with open(WORK / "build.log", "w") as log:
        done = subprocess.Popen(["scripts/build-app.sh"], cwd=source, env=dict(os.environ, RECALL_SIGN_IDENTITY="-"), stdin=subprocess.DEVNULL, stdout=log, stderr=log, start_new_session=True)
        try:
            code = done.wait(1500)
        except subprocess.TimeoutExpired:
            os.killpg(done.pid, signal.SIGKILL)
            code = "more than 25 minutes"
    must(code == 0, f"the app didn't build: {code} " + " | ".join([line for line in (WORK / "build.log").read_text(errors="replace").splitlines() if "error:" in line][:5]))
    out("/usr/bin/ditto", source / "build/Recall.app", APP)
    out("/usr/bin/plutil", "-replace", "CFBundleIdentifier", "-string", BUNDLE, APP / "Contents/Info.plist")
    out("/usr/bin/codesign", "--force", "--sign", "-", "--identifier", BUNDLE, "--preserve-metadata=entitlements,flags,runtime", APP)
    must(subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(APP)]).returncode == 0, "the test copy's signature")
    say("APP BUILT in", round(time.time() - began), "s")


def without_high_sound(samples, rate=24000, cutoff=3000):
    values = list(map(float, samples))
    for quality in (0.5098, 0.6013, 0.9000, 2.5629):
        turn = 2 * math.pi * cutoff / rate
        bend, middle = math.sin(turn) / (2 * quality), math.cos(turn)
        whole = 1 + bend
        first, second = (1 - middle) / 2 / whole, (1 - middle) / whole
        back, further = -2 * middle / whole, (1 - bend) / whole
        x1 = x2 = y1 = y2 = 0.0
        for index, value in enumerate(values):
            result = first * value + second * x1 + first * x2 - back * y1 - further * y2
            x2, x1, y2, y1 = x1, value, y1, result
            values[index] = result
    return values


def make_apps():
    (WORK / "helper.swift").write_text(SWIFT)
    must(subprocess.run(["xcrun", "swiftc", "-O", "-swift-version", "5", str(WORK / "helper.swift"), "-o", str(HELPER)]).returncode == 0, "the helper didn't build")
    for name, hertz in TONES.items():
        voice, text = TEXTS[name]
        spoken, mixed = WORK / f"{name}-voice.wav", WORK / f"{name}.wav"
        for choice in (["-v", voice], []):
            out("/usr/bin/say", *choice, "-o", spoken, "--file-format=WAVE", "--data-format=LEI16@24000", text, limit=120)
            if spoken.exists() and spoken.stat().st_size > 100_000:
                break
        must(spoken.exists() and spoken.stat().st_size > 100_000, f"no voice for {name}")
        with wave.open(str(spoken)) as file:
            must(file.getnchannels() == 1 and file.getframerate() == 24000, f"the voice of {name}")
            samples = array.array("h", file.readframes(file.getnframes()))
        voice_only = without_high_sound(samples)
        loudest = max(1, max(abs(each) for each in voice_only))
        for index, each in enumerate(voice_only):
            samples[index] = int(each / loudest * 9500 + 420 * math.sin(2 * math.pi * hertz * index / 24000))
        with wave.open(str(mixed), "wb") as file:
            file.setparams((1, 2, 24000, 0, "NONE", ""))
            file.writeframes(samples.tobytes())
        contents = WORK / f"{name}.app/Contents"
        (contents / "MacOS").mkdir(parents=True)
        (contents / "MacOS/speaker").write_bytes(HELPER.read_bytes())
        (contents / "MacOS/speaker").chmod(0o755)
        (contents / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": f"test.example.sound.{name}", "CFBundleName": f"Made-up {name}", "CFBundleExecutable": "speaker", "CFBundlePackageType": "APPL", "LSUIElement": name == "tray"}))
        out("/usr/bin/codesign", "-f", "-s", "-", contents.parent)


def levels(path):
    rows = []
    for line in out(HELPER, "levels", path, *TONES.values(), limit=300).splitlines():
        words = line.split()
        if len(words) == 1 + len(TONES):
            rows.append((float(words[0]), [tuple(map(float, word.split("/"))) for word in words[1:]]))
    return rows


def is_there(level):
    return level[0] > -56 and level[1] > 12


def encoded(path):
    clip = path.with_suffix(".m4a")
    out("/usr/bin/afconvert", "-f", "m4af", "-d", "aac@16000", "-b", "24000", path, clip)
    return levels(clip)


def samples_of(name):
    with wave.open(str(WORK / f"{name}.wav")) as file:
        return array.array("h", file.readframes(file.getnframes()))


def try_the_measure():
    talk, late, tray = (samples_of(name) for name in ("talk", "late", "tray"))
    wrong, found, highest, turns = 0, 0, -200.0, 8
    for turn in range(turns):
        mixed = array.array("h", (max(-32768, min(32767, talk[(index + turn * 17_000) % len(talk)] + late[(index + turn * 61_000) % len(late)])) for index in range(24_000 * 30)))
        for index in range(240_000 + turn * 1_700, 240_000 + turn * 1_700 + 2_400):
            mixed[index] = max(-32768, min(32767, mixed[index] + tray[index % len(tray)]))
        with wave.open(str(WORK / f"mixed-{turn}.wav"), "wb") as file:
            file.setparams((1, 2, 24000, 0, "NONE", ""))
            file.writeframes(mixed.tobytes())
        for at, each in encoded(WORK / f"mixed-{turn}.wav"):
            if not 9.6 <= at <= 10.9:
                highest = max(highest, each[1][0])
                wrong += is_there(each[1])
        found += any(9.6 <= at <= 10.9 and is_there(each[1]) for at, each in encoded(WORK / f"mixed-{turn}.wav"))
    check(found == turns and wrong == 0 and highest < -62, "the measure finds 0.1 s of tray between two other voices, and nothing else", found, "of", turns, "| false ones", wrong, "| loudest without tray", highest, "dB, the limit is -56")
    for name in TONES:
        rows = encoded(WORK / f"{name}.wav")
        seen = {other: sum(is_there(row[1][place]) for row in rows) for place, other in enumerate(TONES)}
        good = len(rows) > 20 and seen[name] >= 0.9 * len(rows) and not any(is_there(row[1][place]) for row in rows for place, other in enumerate(TONES) if other != name)
        check(good, f"the measure finds only {name} in its own sound", len(rows), "pieces", seen)


class Opened:
    """An app opened the way a person opens it, so launchd is its parent."""

    def __init__(self, app, name, *words, env={}):
        self.log = WORK / f"{name}.log"
        self.log.touch()
        known = set(self.numbers(app))
        variables = [part for key, word in env.items() for part in ("--env", f"{key}={word}")]
        said = out("/usr/bin/open", "-n", "-g", "--stdout", self.log, "--stderr", self.log, *variables, app, *(["--args", *words] if words else []))
        found = until(30, lambda: {number for number in set(self.numbers(app)) - known if out(HELPER, "chain", number) == "CHAIN [1]"})
        must(found and len(found) == 1, f"{name} didn't open: {said[-200:]} {found}")
        self.pid = found.pop()
        say("    opened", name, self.pid, "by launchd")

    @staticmethod
    def numbers(app):
        inside = str(pathlib.Path(app) / "Contents/MacOS") + "/"
        rows = out("/bin/ps", "-axo", "pid=,comm=").splitlines()
        return [int(row.split(None, 1)[0]) for row in rows if row.split(None, 1)[1:] and row.split(None, 1)[1].startswith(inside)]

    def runs(self):
        try:
            os.kill(self.pid, 0)
            return True
        except ProcessLookupError:
            return False

    def end(self, by=signal.SIGTERM, limit=15):
        if self.runs():
            os.kill(self.pid, by)
        must(until(limit, lambda: not self.runs()), f"process {self.pid} doesn't end")


def allow(service):
    for path in (pathlib.Path.home() / "Library/Application Support/com.apple.TCC/TCC.db", "/Library/Application Support/com.apple.TCC/TCC.db"):
        out("/usr/bin/sudo", "-n", "/usr/bin/sqlite3", path, f"CREATE TEMP TABLE t AS SELECT * FROM access WHERE client='/bin/bash' AND indirect_object_identifier='UNUSED' LIMIT 1; UPDATE t SET service='{service}', client='{BUNDLE}', client_type=0, csreq=NULL, auth_value=2; INSERT OR REPLACE INTO access SELECT * FROM t;")
    given = out("/usr/bin/sudo", "-n", "/usr/bin/sqlite3", path, f"SELECT auth_value FROM access WHERE client='{BUNDLE}' AND service='{service}';")
    must(given == "2", f"no permission row for {service}: {given[-200:]}")


def launch(name, window):
    log = WORK / f"{name}.log"
    before = log.read_text().count("PLAYS true") if log.exists() else 0
    app = Opened(WORK / f"{name}.app", name, "speak", str(WORK / f"{name}.wav"), "window" if window else "none")
    must(until(15, lambda: log.read_text().count("PLAYS true") > before), f"{name} doesn't play")
    return app


def leave_out(apps):
    text = json.dumps({"recordPrivateWindows": True, "visualRecord": {"enabled": False}, "excludedBundleIDs": apps, "excludedHosts": []})
    path = DATA / "config.json"
    path.with_suffix(".new").write_text(text)
    path.with_suffix(".new").chmod(0o600)
    os.replace(path.with_suffix(".new"), path)


def status():
    try:
        return json.loads((DATA / "app-status.json").read_text())
    except (OSError, ValueError):
        return {}


def sound():
    return next((line.replace("\n", " ") for line in status().get("sources") or [] if line.startswith("Audio")), "no line about sound")


def answer():
    said = out(HELPER, "answer")
    if said.startswith("ANSWERED"):
        say("    macOS asked:", said)
    return False


def prepare_recall():
    DATA.mkdir(mode=0o700)
    build = out("/usr/sbin/sysctl", "-n", "kern.osversion")
    (DATA / "lock-check.json").write_text(json.dumps({"build": build, "learnedAt": "2026-12-22T00:00:00Z"}))
    (DATA / "lock-check.json").chmod(0o600)
    say(out(HELPER, "access"))
    for service in ("kTCCServiceAccessibility", "kTCCServiceScreenCapture", "kTCCServiceMicrophone"):
        allow(service)
    out("/usr/bin/sudo", "-n", "/usr/bin/pkill", "-x", "tccd")
    time.sleep(3)


def start_recall(left_out):
    leave_out(left_out)
    names = ("RECALL_DATA_DIR", "RECALL_MODELS_DIR", "RECALL_KEYCHAIN_SERVICE", "RECALL_VIDEO_SEGMENT_SECONDS")
    process = Opened(APP, "recall", env={name: ENV[name] for name in names})
    must(until(60, lambda: status().get("pid") == process.pid), "Recall writes no status")
    if not until(15, lambda: status().get("state") == "recording"):
        pressed = until(20, lambda: out(HELPER, "press", process.pid, "Start recording") == "PRESSED 0", 1)
        time.sleep(4)
        out(HELPER, "press", process.pid, "Done")
        if not until(30, lambda: answer() or status().get("state") == "recording"):
            say("    the button didn't start it:", pressed, out(CLI, "resume", env=ENV)[-200:])
    must(until(60, lambda: answer() or status().get("state") == "recording"), f"Recall doesn't record: {status().get('state')} {status().get('message')}")
    say("   ", out(CLI, "call-mode", "on", env=ENV)[-200:])
    must(until(90, lambda: answer() or "system recording" in sound() or "system saving nothing" in sound(), 2), "Call Mode doesn't record: " + sound())
    return process


def end_recall(process):
    subprocess.Popen([CLI, "quit"], env=HOOKS, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    ended = until(60, lambda: not process.runs())
    if not ended:
        os.kill(process.pid, signal.SIGKILL)
        until(10, lambda: not process.runs())
    return bool(ended)


def turn_window(app, name, shown):
    before = (WORK / f"{name}.log").read_text().count("WINDOW")
    os.kill(app.pid, signal.SIGUSR2)
    must(until(10, lambda: (WORK / f"{name}.log").read_text().count("WINDOW") > before), f"{name} didn't turn its window")
    last = [line for line in (WORK / f"{name}.log").read_text().splitlines() if line.startswith("WINDOW")][-1]
    must(last == f"WINDOW {'true' if shown else 'false'} PLAYING true", f"{name}: {last}")


def show_seconds(span, heard):
    """One sign for each second: # there, . missing, one line for each app in Recall's clips and in the separate recording."""
    rows = []
    log = WORK / "ear.log"
    for line in log.read_text().splitlines() if log.exists() else []:
        words = line.split()
        if words[:1] == ["EAR"] and len(words) == 2 + len(TONES):
            rows.append((float(words[1]), [tuple(map(float, word.split("/"))) for word in words[2:]]))
        elif words[:2] != ["EAR", "LISTENS"]:
            say("    the separate recording said:", line[:200])
    notes = []
    for line in (DATA / "sound-notes.log").read_text().splitlines():
        words = line.split(" ", 4)
        notes.append((float(words[0]), words[1], " ".join(words[2:])))
    last_list = None
    for name, (begin, end) in span.items():
        say("  SECONDS", name, round(end - begin))
        for place, app in enumerate(TONES):
            clips = {int(at - begin) for at in heard(app, begin, end)}
            say("    ", f"{app} in Recall's clips  ", "".join("#" if second in clips else "." for second in range(int(end - begin))))
            beside = [(at, found[place]) for at, found in rows if begin <= at < end]
            if beside:
                there = {int(at - begin) for at, level in beside if is_there(level)}
                known = {int(at - begin) for at, level in beside}
                say("    ", f"{app} beside, every app  ", "".join("#" if second in there else "." if second in known else " " for second in range(int(end - begin))))
        for at, what, text in notes:
            if begin <= at < end:
                if what == "list":
                    if text == last_list:
                        continue
                    last_list = text
                say("    ", f"{at - begin:5.1f} s", what, text)


def main():
    say("COMMIT", COMMIT, "MACOS", out("/usr/bin/sw_vers", "-productVersion"), out("/usr/bin/sw_vers", "-buildVersion"))
    build()
    make_apps()
    try_the_measure()
    caffeinate = subprocess.Popen(["/usr/bin/caffeinate", "-d", "-i", "-w", str(os.getpid())])
    apps, process, phases, ear = {}, None, [], None

    def phase(name, seconds):
        phases.append([name, time.time(), None])
        lines = []
        while time.time() < phases[-1][1] + seconds:
            if not lines or lines[-1] != sound():
                lines.append(sound())
            answer()
            time.sleep(1)
        phases[-1][2] = time.time()
        for line in lines[:8]:
            say("   ", name, "|", line[:300])
        return lines

    naming, quits = {}, []

    def listed(when):
        said = out(HELPER, "listed", "test.example.sound.tray")
        say("    macOS lists tray", when, "|", said)
        return said

    def new_way(name, lines):
        naming[name] = "other apps without a window" in lines[-1]
        naming[name + ", macOS doesn't list tray"] = listed("at the end of: " + name) == "LISTED false" and apps["tray"].runs()

    prepare_recall()
    try:
        apps["talk"] = launch("talk", True)
        apps["tray"] = launch("tray", False)
        process = start_recall([])
        time.sleep(5)
        phase("all allowed", 40)
        quits.append(end_recall(process))
        closed = time.time()
        process = start_recall(["test.example.sound.tray"])
        new_way("tray left out", phase("tray left out", 60))
        apps["late"] = launch("late", True)
        new_way("another app opens", phase("another app opens", 45))
        turn_window(apps["tray"], "tray", True)
        phase("tray opens a window", 45)
        listed("with a window")
        turn_window(apps["tray"], "tray", False)
        time.sleep(3)
        listed("3 s after its window closed")
        apps["tray"].end()
        apps["tray"] = launch("tray", False)
        new_way("tray starts again without a window", phase("tray starts again without a window", 60))
        apps["tray"].end()
        phase("tray quits", 40)
        for turn in range(1, ROUNDS + 1):
            if turn == ROUNDS // 2 + 1:
                ear = subprocess.Popen([HELPER, "ear", *map(str, TONES.values())], stdin=subprocess.DEVNULL, stdout=open(WORK / "ear.log", "w"), stderr=subprocess.STDOUT)
                say("    the separate recording listens:", bool(until(20, lambda: answer() or "EAR LISTENS" in (WORK / "ear.log").read_text())))
            apps["tray"] = launch("tray", False)
            phase(f"round {turn}, tray plays without a window", 30)
            apps["tray"].end()
            phase(f"round {turn}, tray has quit", 15)
        time.sleep(40)
        quits.append(end_recall(process))
        apps["tray"] = launch("tray", False)
        process = start_recall([])
        time.sleep(5)
        phase("all allowed again", 40)
    finally:
        if ear:
            ear.kill()
        for app in apps.values():
            if app.runs():
                os.kill(app.pid, signal.SIGKILL)
    time.sleep(45)
    first, last = phases[0][1] - 20, phases[-1][2] + 20
    listed = out(CLI, "debug", "clips", first, last, env=HOOKS)
    must("CLIPS READ" in listed, "the clips can't be read: " + listed[-300:])
    pieces = []
    for number, begin, end in re.findall(r"CLIP (\d+) system ([\d.]+) ([\d.]+)", listed):
        clip = WORK / f"clip-{number}.m4a"
        said = out(CLI, "audio", "export", number, "--out", clip, env=ENV)
        must(clip.exists(), f"clip {number} can't be exported: {said[-200:]}")
        rows = levels(clip)
        must(len(rows) >= 8 * (float(end) - float(begin)) - 5, f"clip {number} can't be measured: {len(rows)} pieces of {float(end) - float(begin):.1f} s")
        pieces += [(float(begin) + at, found) for at, found in rows]
    say("PIECES", len(pieces), "of 0.25 s, one every 0.125 s, in saved clips of app sound")
    must(pieces, "no app sound was saved at all")
    place = {name: index for index, name in enumerate(TONES)}

    def heard(name, begin, end):
        return [at for at, found in pieces if begin <= at < end and is_there(found[place[name]])]

    def share(name, begin, end):
        return len(heard(name, begin, end)) / max(1, (end - begin) * 8)

    def gap(name, begin, end):
        marks = [begin] + sorted(heard(name, begin, end)) + [end]
        return max(after - before for before, after in zip(marks, marks[1:]))

    span = {name: (begin, end) for name, begin, end in phases}
    for name, (begin, end) in span.items():
        say("   ", name, {app: f"{share(app, begin, end):.0%}, longest gap {gap(app, begin, end):.1f} s" for app in TONES})
    show_seconds(span, heard)
    for name in ("all allowed", "all allowed again"):
        begin, end = span[name]
        check(share("tray", begin + 5, end - 5) >= 0.75, f"control, {name}: tray is recorded", f"{share('tray', begin + 5, end - 5):.0%}")
    begin, end = span["tray left out"]
    check(share("talk", begin + 12, end) >= 0.75, "tray left out, no window: talk goes on", f"{share('talk', begin + 12, end):.0%} from 12 s on, longest gap {gap('talk', begin, end):.1f} s")
    for name, found in naming.items():
        check(found, name if "macOS" in name else f"{name}: the status names the case")
    for name in ("another app opens", "tray opens a window", "tray starts again without a window", "tray quits"):
        begin, end = span[name]
        check(share("talk", begin + 12, end) >= 0.75, f"{name}: talk goes on", f"{share('talk', begin + 12, end):.0%} from 12 s on, longest gap {gap('talk', begin, end):.1f} s")
        check(share("late", begin + 12, end) >= 0.75, f"{name}: late is recorded", f"{share('late', begin + 12, end):.0%} from 12 s on")
    for name, (begin, end) in span.items():
        if name.startswith("round"):
            for app in ("talk", "late"):
                check(share(app, begin + 12, end) >= 0.75, f"{name}: {app} is recorded", f"{share(app, begin + 12, end):.0%} from 12 s on")
    begin, end = closed, span[f"round {ROUNDS}, tray has quit"][1]
    heard_tray = [(round(at - begin, 2), found[place["tray"]]) for at, found in pieces if begin <= at < end and is_there(found[place["tray"]])]
    check(not heard_tray, "tray is in no clip of app sound from before Recall starts with it left out until it quits", len(heard_tray), "pieces", heard_tray[:12])
    say("    loudest at tray's tone meanwhile:", max((found[place["tray"]][0] for at, found in pieces if begin <= at < end), default="no clip"), "dB, the limit is -56")
    quits.append(end_recall(process))
    caffeinate.kill()
    reports = [path.name for path in (pathlib.Path.home() / "Library/Logs/DiagnosticReports").glob("*") if path.name.lower().startswith("recall") and path.stat().st_mtime > started]
    check(all(quits) and not reports, "Recall quits each time, no crash report", quits, reports)
    say("TOOK", round(time.time() - started), "s")
    say("Not tried: leaving an app out in Settings while Recall runs.")
    say(f"CHECKS: {len(checks)} ran, {sum(not each for each in checks)} failed")
    sys.exit(0 if all(checks) else 1)


try:
    main()
except Exception as error:
    must(False, repr(error)[:600])
