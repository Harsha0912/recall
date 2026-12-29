import AppKit
import ScreenCaptureKit

setvbuf(stdout, nil, _IOLBF, 0)

func virtualMac() -> Bool {
    var value: Int32 = 0
    var size = MemoryLayout<Int32>.size
    return sysctlbyname("kern.hv_vmm_present", &value, &size, nil, 0) == 0 && value == 1
}

guard virtualMac(), ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" else {
    print("ONLY ON A VIRTUAL MAC")
    exit(3)
}

let words = ProcessInfo.processInfo.arguments
let clockStart = ContinuousClock.now
func seconds() -> Int { Int((ContinuousClock.now - clockStart).components.seconds) }
func say(_ line: String) { print("\(seconds()) s: \(line)") }

func pause(_ time: Double) async { try? await Task.sleep(for: .seconds(time)) }

struct Service: Equatable {
    var process: pid_t
    var born: UInt64

    static func current() -> Service? {
        var all = [pid_t](repeating: 0, count: 8192)
        let found = Int(proc_listallpids(&all, Int32(all.count * MemoryLayout<pid_t>.size)))
        let ours = all.prefix(max(0, found)).filter { process in
            var name = [CChar](repeating: 0, count: 64)
            return proc_name(process, &name, 64) > 0 && String(cString: name) == "replayd"
        }
        .compactMap { process -> Service? in
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(process, PROC_PIDTBSDINFO, 0, &info, size) == size,
                info.pbi_uid == getuid()
            else { return nil }
            return Service(
                process: process,
                born: info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
            )
        }
        return ours.count == 1 ? ours[0] : nil
    }

    func files() -> Count? {
        let one = MemoryLayout<proc_fdinfo>.stride
        var list = [proc_fdinfo](repeating: proc_fdinfo(), count: 2048)
        let bytes = proc_pidinfo(process, PROC_PIDLISTFDS, 0, &list, Int32(list.count * one))
        guard bytes > 0 else { return nil }
        let used = list.prefix(Int(bytes) / one)
        let pipes = used.filter { $0.proc_fdtype == UInt32(PROX_FDTYPE_PIPE) }.count
        return Count(service: self, all: used.count, pipes: pipes)
    }
}

struct Count: Equatable {
    var service: Service
    var all: Int
    var pipes: Int
}

extension Count? {
    var text: String { map { "\($0.all) (\($0.pipes))" } ?? "none" }
}

final class Heard: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var pictureCount = 0
    private var soundCount = 0
    private var error = 0
    private var startError = 0
    var pictures: Int { lock.withLock { pictureCount } }
    var sounds: Int { lock.withLock { soundCount } }
    var ended: Int { lock.withLock { error } }
    var startCode: Int { lock.withLock { startError } }
    func startFailed(_ error: any Error) { lock.withLock { startError = (error as NSError).code } }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sample: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        if type == .audio { return lock.withLock { soundCount += 1 } }
        guard type == .screen, CMSampleBufferGetImageBuffer(sample) != nil else { return }
        lock.withLock { pictureCount += 1 }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        lock.withLock { self.error = (error as NSError).code }
    }

    func first(within limit: Double = 3) async -> Bool {
        let end = ContinuousClock.now + .seconds(limit)
        while ContinuousClock.now < end {
            if pictures > 0 { return true }
            await pause(0.005)
        }
        return false
    }
}

@Sendable func content() async throws -> SCShareableContent {
    try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
}

func filters() async throws -> (SCContentFilter, SCContentFilter) {
    let content = try await content()
    guard let display = content.displays.first, content.applications.count > 1 else {
        throw CancellationError()
    }
    let fewer = Array(content.applications.sorted { $0.processID < $1.processID }.dropFirst())
    return (
        SCContentFilter(display: display, including: content.applications, exceptingWindows: []),
        SCContentFilter(display: display, including: fewer, exceptingWindows: [])
    )
}

@Sendable func settings(sound: Bool = false, every interval: Double = 0.1) -> SCStreamConfiguration
{
    let settings = SCStreamConfiguration()
    settings.width = sound ? 2 : 640
    settings.height = sound ? 2 : 400
    settings.capturesAudio = sound
    settings.minimumFrameInterval = CMTime(seconds: interval, preferredTimescale: 600)
    settings.queueDepth = 4
    return settings
}

let queue = DispatchQueue(label: "pictures")

final class Open: @unchecked Sendable {
    let stream: SCStream
    let heard = Heard()
    private let sound: Bool

    init(_ filter: SCContentFilter, sound: Bool = false) throws {
        self.sound = sound
        stream = SCStream(filter: filter, configuration: settings(sound: sound), delegate: heard)
        try stream.addStreamOutput(heard, type: .screen, sampleHandlerQueue: queue)
        if sound { try stream.addStreamOutput(heard, type: .audio, sampleHandlerQueue: queue) }
    }

    func start() async throws {
        do { try await stream.startCapture() } catch {
            heard.startFailed(error)
            throw error
        }
    }

    func stop(keepingOutput: Bool = false) async throws {
        if !keepingOutput {
            try? stream.removeStreamOutput(heard, type: .screen)
            if sound { try? stream.removeStreamOutput(heard, type: .audio) }
        }
        try await stream.stopCapture()
    }
}

final class Request: @unchecked Sendable {
    private let lock = NSLock()
    private var began: ContinuousClock.Instant?
    private var ended: ContinuousClock.Instant?
    private var error = 0

    init(_ ask: @escaping @Sendable () async throws -> Void) {
        Task {
            self.lock.withLock { self.began = .now }
            var code = 0
            do { try await ask() } catch { code = (error as NSError).code }
            let last = code
            self.lock.withLock {
                self.error = last
                self.ended = .now
            }
        }
    }

    static func list() -> Request { Request { _ = try await content() } }

    var code: Int { lock.withLock { error } }

    var took: Int? {
        lock.withLock {
            guard let began, let ended else { return nil }
            return Int((ended - began) / .milliseconds(1))
        }
    }

    func wait(_ limit: Double = 2) async -> Bool {
        let end = ContinuousClock.now + .seconds(limit)
        while ContinuousClock.now < end {
            if lock.withLock({ ended != nil }) { return true }
            await pause(0.005)
        }
        return false
    }

    func order(_ start: ContinuousClock.Instant, _ end: ContinuousClock.Instant) -> Order {
        lock.withLock {
            guard let began, began < end else { return .apart }
            if let ended, ended < start { return .apart }
            return began <= start ? .open : .later
        }
    }
}

enum Order { case open, later, apart }

let steps: [Double] = [0, 0.002, 0.005, 0.01, 0.02, 0.05, 0.1, 0.3]

final class Rounds: @unchecked Sendable {
    private let end = ContinuousClock.now + .seconds(28)
    private var done = 0
    private var started = 0
    private var open = 0
    private var later = 0
    private var silent = 0
    private var failed = 0
    private var unanswered = 0
    private var hungStarts = 0
    private var hungStops = 0
    private var code = 0
    private var requestCode = 0
    private var times: [Int] = []
    private var grew: [Order: Int] = [:]
    private var first = 0
    private var last = 0
    private var order = Order.apart

    var number: Int { done }
    func gotNothing(_ yes: Bool) { if yes { silent += 1 } }
    func hasStarted() { started += 1 }

    func fail(_ last: Int) {
        failed += 1
        code = last
    }

    func start(_ stream: Open) async -> Bool {
        let request = Request { try await stream.start() }
        guard await request.wait(3) else {
            hungStarts += 1
            return false
        }
        guard request.code == 0 else {
            fail(request.code)
            return false
        }
        started += 1
        return true
    }

    func stopped(_ request: Request) async {
        guard await request.wait(3) else { return hungStops += 1 }
        if request.code != 0 { fail(request.code) }
    }

    func note(_ found: Order) {
        guard order == .apart, found != .apart else { return }
        order = found
        if found == .open { open += 1 } else { later += 1 }
    }

    func finish(_ request: Request) async {
        guard await request.wait() else { return unanswered += 1 }
        if request.code != 0 { requestCode = request.code }
        if let took = request.took { times.append(took) }
    }

    func each(most: Int = 200, _ work: () async throws -> Void) async {
        guard var base = await count()?.pipes else { return }
        first = base
        last = base
        while done < most, ContinuousClock.now < end, base < 150 {
            order = .apart
            do { try await work() } catch { fail((error as NSError).code) }
            done += 1
            var now = await count()?.pipes
            for _ in 0..<30 {
                guard let pipes = now, pipes > base else { break }
                await pause(0.05)
                now = await count()?.pipes
            }
            if let now {
                if now > base { grew[order, default: 0] += 1 }
                base = now
                last = now
            }
            report("SO FAR")
        }
    }

    func report(_ word: String) {
        let sorted = times.sorted()
        let time = sorted.isEmpty ? "none" : "\(sorted[sorted.count / 2]) most \(sorted.last ?? 0)"
        print(
            "\(word) \(done) started \(started) | request open \(open) later \(later) unanswered \(unanswered) ms \(time) code \(requestCode) | grew open \(grew[.open] ?? 0) later \(grew[.later] ?? 0) apart \(grew[.apart] ?? 0) pipes \(first) to \(last) | unanswered starts \(hungStarts) stops \(hungStops) | silent \(silent) failed \(failed) code \(code)"
        )
    }
}

func stop(
    _ stream: Open,
    beside request: Request?,
    _ rounds: Rounds,
    keepingOutput: Bool = false
) async {
    let began = ContinuousClock.now
    await rounds.stopped(Request { try await stream.stop(keepingOutput: keepingOutput) })
    if let request {
        rounds.note(request.order(began, .now))
        await rounds.finish(request)
    }
}

func finish(_ rounds: Rounds) async -> Never {
    rounds.report("ROUNDS")
    print("RESTING")
    await pause(5)
    exit(0)
}

func child(_ way: String) async throws {
    let (one, other) = try await filters()
    let rounds = Rounds()
    switch way {
    case "warm":
        let open = try Open(one)
        try await open.start()
        _ = await open.heard.first()
        try? await open.stop()
        exit(0)
    case "clean", "keep-output", "list-at-stop", "list-at-start", "sound", "sound-list":
        let sound = way.hasPrefix("sound")
        await rounds.each {
            let open = try Open(one, sound: sound)
            let early = way == "list-at-start" ? Request.list() : nil
            if early != nil { await pause(.random(in: 0...0.02)) }
            let startBegan = ContinuousClock.now
            let isOpen = await rounds.start(open)
            if let early {
                rounds.note(early.order(startBegan, .now))
                await rounds.finish(early)
            }
            guard isOpen else { return }
            if sound {
                await pause(0.1)
            } else {
                rounds.gotNothing(!(await open.heard.first()))
            }
            let late = way == "list-at-stop" || way == "sound-list" ? Request.list() : nil
            if late != nil { await pause(steps.randomElement() ?? 0) }
            await stop(open, beside: late, rounds, keepingOutput: way == "keep-output")
        }
    case "list-then-stop", "filter-at-stop", "filter-then-stop", "picture-at-stop",
        "picture-then-stop", "settings-at-stop", "slow-filter-at-stop", "slow-filter-then-stop",
        "slow-picture-at-stop":
        await rounds.each {
            let open = try Open(one)
            guard await rounds.start(open) else { return }
            rounds.gotNothing(!(await open.heard.first()))
            if way.hasPrefix("slow") {
                try await open.stream.updateConfiguration(settings(every: 5))
                await pause(0.2)
            }
            let request = Request {
                if way.hasPrefix("list") {
                    _ = try await content()
                } else if way.hasPrefix("settings") {
                    try await open.stream.updateConfiguration(settings(every: 5))
                } else if way.contains("picture") {
                    _ = try await SCScreenshotManager.captureSampleBuffer(
                        contentFilter: one,
                        configuration: settings()
                    )
                } else {
                    try await open.stream.updateContentFilter(other)
                }
            }
            if way.contains("then") {
                _ = await request.wait(6)
            } else {
                await pause(steps.randomElement() ?? 0)
            }
            await stop(open, beside: request, rounds)
        }
    case "both":
        await rounds.each {
            let pictures = try Open(one)
            let sound = try Open(one, sound: true)
            async let first = rounds.start(pictures)
            async let second = rounds.start(sound)
            _ = await (first, second)
            rounds.gotNothing(!(await pictures.heard.first()))
            let list = Request.list()
            await pause(steps.randomElement() ?? 0)
            let began = ContinuousClock.now
            let third = Request { try await pictures.stop() }
            let fourth = Request { try await sound.stop() }
            await rounds.stopped(third)
            await rounds.stopped(fourth)
            rounds.note(list.order(began, .now))
            await rounds.finish(list)
        }
    case "cut-start":
        await rounds.each {
            let open = try Open(one)
            async let starting = rounds.start(open)
            await pause(.random(in: 0...0.04))
            _ = await Request { try await open.stop() }.wait(3)
            if await starting { await stop(open, beside: nil, rounds) }
        }
    case "filter", "filter-list", "settings", "picture-filter":
        let open = try Open(one)
        try await open.start()
        rounds.hasStarted()
        rounds.gotNothing(!(await open.heard.first()))
        await rounds.each {
            let list = way == "filter-list" ? Request.list() : nil
            let next = rounds.number % 2 == 0 ? other : one
            let began = ContinuousClock.now
            if way == "settings" {
                try await open.stream.updateConfiguration(
                    settings(every: rounds.number % 2 == 0 ? 5 : 0.1)
                )
            } else if way == "picture-filter" {
                async let picture = SCScreenshotManager.captureSampleBuffer(
                    contentFilter: one,
                    configuration: settings()
                )
                try await open.stream.updateContentFilter(next)
                _ = try await picture
            } else {
                try await open.stream.updateContentFilter(next)
            }
            if let list {
                rounds.note(list.order(began, .now))
                await rounds.finish(list)
            }
        }
        rounds.report("STILL OPEN")
        await stop(open, beside: nil, rounds)
    case "picture", "picture-list":
        await rounds.each {
            let list = way == "picture-list" ? Request.list() : nil
            if list != nil { await pause(.random(in: 0...0.02)) }
            let began = ContinuousClock.now
            _ = try await SCScreenshotManager.captureSampleBuffer(
                contentFilter: one,
                configuration: settings()
            )
            if let list {
                rounds.note(list.order(began, .now))
                await rounds.finish(list)
            }
        }
    case "lists":
        await rounds.each {
            let many = [Request.list(), Request.list(), Request.list()]
            for list in many { await rounds.finish(list) }
        }
    case "sound-swap":
        var open = try Open(one, sound: true)
        try await open.start()
        await rounds.each {
            let next = try Open(one, sound: true)
            guard await rounds.start(next) else { return }
            await stop(open, beside: nil, rounds)
            open = next
        }
        await stop(open, beside: nil, rounds)
    case "dropped":
        await rounds.each(most: 20) {
            let open = try Open(one)
            guard await rounds.start(open) else { return }
            rounds.gotNothing(!(await open.heard.first()))
        }
    case "leave", "cut-off":
        print("STARTING")
        let open = try Open(one)
        try await open.start()
        _ = await open.heard.first()
        if way == "cut-off" { await pause(20) }
        let list = Request.list()
        await pause(.random(in: 0...0.04))
        withExtendedLifetime((open, list)) {}
        exit(0)
    case "hold":
        var many: [Open] = []
        var code = 0
        while many.count < 60 {
            guard let open = try? Open(one) else { break }
            many.append(open)
            let start = Task { () -> Int in
                do { try await open.start() } catch { return (error as NSError).code }
                return 0
            }
            guard await open.heard.first(within: 4) else {
                start.cancel()
                code = open.heard.startCode == 0 ? open.heard.ended : open.heard.startCode
                break
            }
        }
        let working = many.filter { $0.heard.pictures > 0 }.count
        print("HELD \(working) of \(many.count) code \(code)")
        await pause(110)
        withExtendedLifetime(many) {}
        exit(0)
    case "listen":
        let open = try Open(one)
        let start = Task { () -> Int in
            do { try await open.start() } catch { return (error as NSError).code }
            return 0
        }
        for _ in 0..<170 {
            let before = open.heard.pictures
            await pause(1)
            print("PICTURES \(open.heard.pictures - before)")
            if open.heard.startCode != 0 { print("START CODE \(open.heard.startCode)") }
        }
        withExtendedLifetime(start) {}
        exit(0)
    case "ask":
        let sound = try Open(one, sound: true)
        let pictures = try Open(one)
        for open in [sound, pictures] {
            Task {
                do {
                    try await open.start()
                    print("START \(open === sound ? "sound" : "pictures") 0")
                } catch {
                    print(
                        "START \(open === sound ? "sound" : "pictures") \((error as NSError).code)")
                }
            }
        }
        Task {
            do {
                let sample = try await SCScreenshotManager.captureSampleBuffer(
                    contentFilter: one,
                    configuration: settings()
                )
                print("SHOT \(CMSampleBufferGetImageBuffer(sample) == nil ? 0 : 1)")
            } catch { print("SHOT CODE \((error as NSError).code)") }
        }
        await pause(5)
        print("PICTURES \(pictures.heard.pictures) SOUNDS \(sound.heard.sounds)")
        withExtendedLifetime((sound, pictures)) {}
        exit(0)
    default: exit(2)
    }
    await finish(rounds)
}

final class Run: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private var text = ""
    private var isClosed = false
    var output: String { lock.withLock { text } }
    var lines: [Substring] { output.split(separator: "\n") }
    var isRunning: Bool { process.isRunning }

    init(_ way: String) throws {
        process.executableURL = Bundle.main.executableURL
        process.arguments = ["child", way]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [self] handle in
            let more = handle.availableData
            lock.withLock {
                text += String(decoding: more, as: UTF8.self)
                if more.isEmpty { isClosed = true }
            }
            if more.isEmpty { handle.readabilityHandler = nil }
        }
        try process.run()
    }

    func waits(_ limit: Double, for word: String? = nil) async -> Bool {
        let end = ContinuousClock.now + .seconds(limit)
        while ContinuousClock.now < end {
            if let word, output.contains(word) { return true }
            if !process.isRunning { return word == nil }
            await pause(0.02)
        }
        return false
    }

    func stopNow() async {
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
        for _ in 0..<50 where !lock.withLock({ isClosed }) { await pause(0.02) }
    }

    var ending: String {
        guard !process.isRunning else { return "running" }
        return process.terminationReason == .exit
            ? "exit \(process.terminationStatus)" : "signal \(process.terminationStatus)"
    }

    var startCode: String {
        lines.last { $0.hasPrefix("START CODE") }.map { " code \($0.dropFirst(11))" } ?? ""
    }

    var perSecond: [Int] {
        lines.compactMap { line in
            let parts = line.split(separator: " ")
            return parts.first == "PICTURES" && parts.count == 2 ? Int(parts[1]) : nil
        }
    }
}

func count() async -> Count? {
    for _ in 0..<8 {
        if let count = Service.current()?.files() { return count }
        await pause(0.25)
    }
    return nil
}

func settled() async -> Count? {
    var last = await count()
    for _ in 0..<10 {
        await pause(0.5)
        let next = await count()
        if let last, let next, last == next { return next }
        last = next
    }
    return last
}

func warm() async {
    for _ in 0..<3 {
        if let run = try? Run("warm") {
            _ = await run.waits(8)
            await run.stopNow()
        }
        if await count() != nil { return }
    }
    say("the service doesn't start")
}

func fresh() async {
    if let old = Service.current() {
        kill(old.process, SIGTERM)
        for _ in 0..<40 where Service.current() == old { await pause(0.25) }
    }
    await warm()
}

func result(_ name: String, _ before: Count?, _ alive: Count?, _ after: Count?, _ rest: String)
    async
{
    var later = ""
    let grew = (after?.all ?? 0) > (before?.all ?? 0)
    let changed = after?.service != before?.service
    if grew {
        await pause(8)
        later = " | 8 s later \((await count()).text)"
    }
    say(
        "\(name) | before \(before.text) resting \(alive.text) after \(after.text)\(later) | same service \(!changed) | \(rest)"
    )
    if grew || changed { await fresh() }
}

func measure(_ way: String) async {
    var before = await settled()
    if before == nil {
        await warm()
        before = await settled()
    }
    guard let run = try? Run(way) else { return say("\(way) | did not run") }
    var steps: [Int] = []
    let watch = Task { () -> [Int] in
        var steps: [Int] = []
        while !Task.isCancelled {
            await pause(5)
            if !Task.isCancelled { steps.append(Service.current()?.files()?.all ?? -1) }
        }
        return steps
    }
    let answered = await run.waits(50, for: "RESTING")
    watch.cancel()
    var alive: Count?
    if answered {
        await pause(3)
        alive = await count()
    }
    let ended = await run.waits(4)
    steps = await watch.value
    let how = ended ? run.ending : "cut off"
    await run.stopNow()
    let words =
        run.lines.last { $0.hasPrefix("ROUNDS") || $0.hasPrefix("SO FAR") }.map(String.init)
        ?? "no answer"
    await result(way, before, alive, await settled(), "\(words) | \(how) | every 5 s \(steps)")
}

func many(_ way: String) async {
    let before = await settled()
    let began = seconds()
    var done = 0
    var pictured = 0
    while done < 25, seconds() - began < 35 {
        guard let run = try? Run(way) else { break }
        if way == "leave" {
            if await run.waits(6) { pictured += 1 }
        } else {
            _ = await run.waits(4, for: "STARTING")
            await pause(.random(in: 0...0.9))
        }
        await run.stopNow()
        done += 1
    }
    await result(way, before, nil, await settled(), "\(done) runs, \(pictured) ended alone")
}

func ask(_ when: String) async {
    guard let run = try? Run("ask") else { return }
    _ = await run.waits(12)
    let how = run.ending
    await run.stopNow()
    say("\(when) | asked: \(run.lines.joined(separator: ", ")) | \(how)")
}

func beside() async {
    await ask("before")
    guard let first = try? Run("listen") else { return }
    await pause(5)
    say("before | first \(first.perSecond)\(first.startCode) | \((await count()).text)")
    guard let hold = try? Run("hold") else { return }
    let filled = await hold.waits(60, for: "HELD")
    say("full \(filled) | \(hold.lines.last ?? "no answer") | \((await count()).text)")
    guard let second = try? Run("listen") else { return }
    await pause(6)
    say("full | first \(first.perSecond.suffix(5)) second \(second.perSecond)\(second.startCode)")
    await ask("full")
    await hold.stopNow()
    await pause(6)
    guard let third = try? Run("listen") else { return }
    await pause(5)
    say(
        "let go | first \(first.perSecond.suffix(5)) second \(second.perSecond.suffix(5))\(second.startCode) third \(third.perSecond)\(third.startCode) | \((await count()).text)"
    )
    await ask("let go")
    for run in [first, second, third] { await run.stopNow() }
}

func displaySizes() async {
    let display = CGMainDisplayID()
    guard let old = CGDisplayCopyDisplayMode(display),
        let modes = CGDisplayCopyAllDisplayModes(display, nil) as? [CGDisplayMode],
        let new = modes.first(where: { $0.width != old.width && $0.isUsableForDesktopGUI() })
    else { return say("display-size | only one size") }
    let before = await settled()
    var done = 0
    for _ in 0..<8 {
        guard let run = try? Run("listen") else { break }
        await pause(1.5)
        CGDisplaySetDisplayMode(display, done % 2 == 0 ? new : old, nil)
        await pause(1)
        await run.stopNow()
        done += 1
    }
    CGDisplaySetDisplayMode(display, old, nil)
    await result("display-size", before, nil, await settled(), "\(done) changes")
}

func parent() async {
    let version = ProcessInfo.processInfo.operatingSystemVersion
    say("macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)")
    guard CGPreflightScreenCaptureAccess() else {
        print("NO ACCESS")
        exit(4)
    }
    say("files open, pipes among them in brackets")
    await warm()
    let ways = [
        "clean", "filter-at-stop", "slow-filter-at-stop", "slow-filter-then-stop",
        "filter-then-stop", "picture-at-stop", "slow-picture-at-stop", "picture-then-stop",
        "list-at-stop", "list-then-stop", "settings-at-stop", "sound-list", "both", "cut-start",
        "picture-list", "filter", "picture", "sound-swap", "settings", "keep-output", "sound",
        "picture-filter", "filter-list", "list-at-start", "dropped", "lists",
    ]
    for way in ways {
        if seconds() < 10 * 60 { await measure(way) } else { say("\(way) | left out, no time") }
    }
    if seconds() < 14 * 60 {
        await fresh()
        await beside()
        await fresh()
    } else {
        say("full | left out, no time")
    }
    for way in ["leave", "cut-off"] {
        if seconds() < 15 * 60 { await many(way) } else { say("\(way) | left out, no time") }
    }
    if seconds() < 16 * 60 { await displaySizes() } else { say("display-size | left out, no time") }
    say("END")
    exit(0)
}

let app = NSApplication.shared
if words.count == 3, words[1] == "child" {
    app.setActivationPolicy(.prohibited)
    Task.detached {
        do { try await child(words[2]) } catch {
            print("STOPPED code \((error as NSError).code)")
            exit(5)
        }
    }
    app.run()
}

final class Blink: NSView {
    var on = false
    override func draw(_ rect: NSRect) {
        (on ? NSColor.white : .black).setFill()
        bounds.fill()
    }
}

app.setActivationPolicy(.accessory)
let window = NSWindow(
    contentRect: NSRect(x: 100, y: 100, width: 300, height: 200),
    styleMask: [.borderless],
    backing: .buffered,
    defer: false
)
let blink = Blink(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
window.contentView = blink
window.level = .floating
window.orderFrontRegardless()
Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
    MainActor.assumeIsolated {
        blink.on.toggle()
        blink.needsDisplay = true
    }
}
DispatchQueue.global().asyncAfter(deadline: .now() + 17.5 * 60) {
    print("TIME IS UP")
    exit(6)
}
Task.detached { await parent() }
app.run()
