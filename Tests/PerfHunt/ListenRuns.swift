import AppKit
import CoreAudio
import CoreMedia
import Foundation
import RecallCore
import ScreenCaptureKit

@testable import RecallAudio
@testable import RecallKit
@testable import RecallScreen
@testable import RecallStorage

func wallTime(_ date: Date = Date()) -> String {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = "HH:mm:ss.S"
    return format.string(from: date)
}

final class Meter: @unchecked Sendable {
    private let lock = NSLock()
    private let name: String
    private var waiting: [Float] = []
    private var state = "nothing yet"
    private var since = Date()
    private var totals: [String: Double] = [:]
    private var lastPiece: Date?
    private var loudestLeftOut = 0.0

    init(_ name: String) { self.name = name }

    func hear(_ samples: [Float], endedAt: Date = Date()) {
        lock.withLock {
            if let lastPiece, endedAt.timeIntervalSince(lastPiece) > 1 {
                let gap = endedAt.timeIntervalSince(lastPiece)
                totals["gap", default: 0] += gap
                say("listen \(wallTime(endedAt)) \(name) no samples for \(f(gap))s")
            }
            lastPiece = endedAt
            waiting += samples
            while waiting.count >= 1_600 {
                let piece = waiting[0..<1_600]
                let kept = ToneLog.strength(piece, tone: 880)
                let left = ToneLog.strength(piece, tone: 440)
                let peak = piece.map(abs).max() ?? 0
                waiting.removeFirst(1_600)
                loudestLeftOut = max(loudestLeftOut, left)
                let next = kept > 0.05 ? "tone" : (peak == 0 ? "ZERO" : "faint")
                totals[next, default: 0] += 0.1
                guard next != state else { continue }
                let at = endedAt.addingTimeInterval(-Double(waiting.count) / 16_000)
                say(
                    "listen \(wallTime(at)) \(name) \(state) for \(f(at.timeIntervalSince(since)))s then \(next) kept \(f(kept, 4)) left_out \(f(left, 4)) peak \(f(Double(peak), 5))"
                )
                state = next
                since = at
            }
        }
    }

    var silentFor: Double {
        lock.withLock { state == "ZERO" ? Date().timeIntervalSince(since) : 0 }
    }

    func line() -> String {
        lock.withLock {
            defer { loudestLeftOut = 0 }
            let sums = totals.sorted { $0.key < $1.key }.map { "\($0.key) \(f($0.value))s" }
            let age = lastPiece.map { f(Date().timeIntervalSince($0)) + "s ago" } ?? "never"
            return "\(name): now \(state), \(sums.joined(separator: ", ")), last piece \(age), loudest left_out \(f(loudestLeftOut, 4))"
        }
    }
}

final class SpySource: SystemAudioSource, @unchecked Sendable {
    let real = ScreenCaptureAudioSource(reportsDelivery: true)
    let meter = Meter("recall-gets")
    let second = Meter("second-gets")
    private let lock = NSLock()
    private var live = 0
    private var opened = 0

    func openSpare(
        session: Int,
        filter: SystemAudioFilter,
        authorized: @escaping @Sendable () -> Bool,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        let id = lock.withLock {
            opened += 1
            return opened
        }
        say("listen \(wallTime()) SECOND \(id) opens, silent for \(f(meter.silentFor))s, filter \(filter)")
        do {
            try await real.openSpare(
                session: session, filter: filter, authorized: authorized,
                onSamples: { [self] piece in
                    (lock.withLock { live == id } ? meter : second).hear(piece.samples)
                    onSamples(piece)
                },
                onStop: { reason in
                    say("listen \(wallTime()) SECOND \(id) ended: \(reason)")
                    onStop(reason)
                }
            )
        } catch {
            say("listen \(wallTime()) SECOND \(id) failed: \(error)")
            throw error
        }
        say("listen \(wallTime()) SECOND \(id) opened")
    }

    func switchToSpare(session: Int) -> Task<Void, Never>? {
        let closing = real.switchToSpare(session: session)
        lock.withLock { if closing != nil { live = opened } }
        say("listen \(wallTime()) SECOND \(opened) switch \(closing == nil ? "refused" : "done")")
        return closing
    }

    func closeSpare() async {
        await real.closeSpare()
        say("listen \(wallTime()) SECOND \(opened) closed")
    }

    var delivery: AudioDelivery? { real.delivery }
    func permission() -> AudioPermission { real.permission() }
    func listedApps(session: Int) async throws -> [ListedApp] {
        try await real.listedApps(session: session)
    }
    func leavesOut(_ app: ListedApp, session: Int) -> Bool { real.leavesOut(app, session: session) }
    func stop(session: Int) async {
        say("listen \(wallTime()) recall stops its capture")
        await real.stop(session: session)
    }

    func start(
        session: Int,
        filter: SystemAudioFilter,
        authorized: @escaping @Sendable () -> Bool,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        say("listen \(wallTime()) recall starts its capture, filter \(filter)")
        try await real.start(
            session: session, filter: filter, authorized: authorized,
            onSamples: { [meter] piece in
                meter.hear(piece.samples)
                onSamples(piece)
            },
            onStop: { reason in
                say("listen \(wallTime()) recall capture ended: \(reason)")
                onStop(reason)
            }
        )
        say("listen \(wallTime()) recall capture started")
    }

    func update(session: Int, filter: SystemAudioFilter) async throws {
        say("listen \(wallTime()) recall changes its filter to \(filter)")
        do {
            try await real.update(session: session, filter: filter)
            say("listen \(wallTime()) recall filter changed")
        } catch {
            say("listen \(wallTime()) recall filter failed \(error)")
            throw error
        }
    }
}

struct SavedMeter: AudioChunkHandler {
    let meter = Meter("recall-saves")

    func handle(_ chunk: AudioChunk) async throws {
        var start = 0
        while start < chunk.samples.count {
            let end = min(start + 1_600, chunk.samples.count)
            meter.hear(
                Array(chunk.samples[start..<end]),
                endedAt: chunk.startedAt.addingTimeInterval(Double(end) / 16_000)
            )
            start = end
        }
    }

    func finishStretches() async {}
    func discardBuffered() async {}
    func discardWaiting() async -> Set<AudioSegment.Identity> { [] }
}

final class PlainListener: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let meter: Meter
    let name: String
    let leavesOut: Bool
    private let queue = DispatchQueue(label: "plain")
    private let lock = NSLock()
    private var stream: SCStream?
    private var stopped = true

    init(_ name: String, leavesOut: Bool) {
        self.name = name
        self.leavesOut = leavesOut
        meter = Meter(name)
    }

    var needsStart: Bool { lock.withLock { stopped } }

    func start() async {
        guard
            let content = try? await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: false
            ),
            let display = content.displays.first
        else { return say("listen \(wallTime()) \(name) got no list") }
        let left = leavesOut
            ? content.applications.filter { $0.bundleIdentifier == ReturnRuns.leftOutApp } : []
        nonisolated(unsafe) let made = SCStream(
            filter: SCContentFilter(
                display: display, excludingApplications: left, exceptingWindows: []
            ),
            configuration: ScreenCaptureAudioSource.configuration, delegate: self
        )
        try? made.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        let answer = await AnswerRuns.answered(10) { answer in
            made.startCapture { answer(AnswerRuns.text($0)) }
        }
        if answer == "ok" {
            lock.withLock {
                stream = made
                stopped = false
            }
        }
        say("listen \(wallTime()) \(name) start \(answer), leaves out \(left.map(\.processID))")
    }

    func stop() async {
        let found = lock.withLock { () -> SCStream? in
            defer { stream = nil }
            return stream
        }
        guard let found else { return }
        nonisolated(unsafe) let old = found
        let answer = await AnswerRuns.answered(10) { answer in
            old.stopCapture { answer(AnswerRuns.text($0)) }
        }
        say("listen \(wallTime()) \(name) stop \(answer)")
    }

    func stream(
        _ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .audio else { return }
        try? buffer.withAudioBufferList { list, _ in
            guard let first = list.first, let data = first.mData else { return }
            let count = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            let samples = data.assumingMemoryBound(to: Float.self)
            meter.hear(Array(UnsafeBufferPointer(start: samples, count: count)))
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        say("listen \(wallTime()) \(name) ended: \(AnswerRuns.text(error))")
        lock.withLock { stopped = true }
    }
}

enum ListenRuns {
    static func number(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value)
        return status == noErr ? value : 999_999
    }

    static func name(_ id: AudioObjectID) -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value)
        guard status == noErr, let value else { return "unknown" }
        return value.takeRetainedValue() as String
    }

    static func device() -> String {
        let id = number(
            AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice
        )
        let kind = number(id, kAudioDevicePropertyTransportType)
        let letters = String(
            [24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((kind >> $0) & 255))) }
        )
        return "output device \(id) \(name(id)) kind \(letters) running \(number(id, kAudioDevicePropertyDeviceIsRunningSomewhere))"
    }

    static func plain(seconds: Int) async throws {
        _ = await MainActor.run { NSApplication.shared }
        guard CGPreflightScreenCaptureAccess() else { return say("listen: NOT ALLOWED") }
        let listeners = [
            PlainListener("plain-all", leavesOut: false),
            PlainListener("plain-leaves", leavesOut: true),
        ]
        let opened = Date()
        var round = 0
        while Date().timeIntervalSince(opened) < Double(seconds) {
            for listener in listeners where listener.needsStart { await listener.start() }
            try await Task.sleep(for: .seconds(2))
            round += 1
            if round % 60 == 0 { for one in listeners { say("listen \(wallTime()) \(one.meter.line())") } }
        }
        for one in listeners { say("listen total \(one.meter.line())") }
    }

    static func compare(_ spy: SpySource, _ round: Int) async {
        say("listen \(wallTime()) COMPARE \(round) recall silent for \(f(spy.meter.silentFor))s")
        for (name, leavesOut) in [("fresh-leaves", true), ("fresh-all", false)] {
            let one = PlainListener("\(name)-\(round)", leavesOut: leavesOut)
            await one.start()
            try? await Task.sleep(for: .seconds(5))
            say("listen \(wallTime()) COMPARE \(one.meter.line())")
            await one.stop()
            say("listen \(wallTime()) COMPARE \(round) after \(name): recall silent for \(f(spy.meter.silentFor))s")
        }
    }

    static func recall(seconds: Int) async throws {
        _ = await MainActor.run { NSApplication.shared }
        guard CGPreflightScreenCaptureAccess() else { return say("listen: NOT ALLOWED") }
        let opened = Date()
        let folder = try scratch("listen")
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = DatabaseKey.random()
        var exclusions = ExclusionList.defaults
        exclusions.bundleIDs.insert(ReturnRuns.leftOutApp)
        let list = exclusions
        var config = RecallConfig(dataDirectory: folder, transcriptionTier: .light)
        config.exclusions = list
        let context = CaptureContext(
            config: config, hardware: .heavy,
            database: try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()),
            mediaFiles: LazyMediaFiles { try EncryptedFileStore(dataDirectory: folder, key: key) }
        )
        var state = RecordingState()
        state.callMode = true
        let frames = FrameRecorder(context: context, reportsSurveyCounts: true)
        let memory = WindowRecords()
        let saved = SavedMeter()
        let spy = SpySource()
        let input = SystemAudioInput(
            silencedApps: {
                await SystemAudioPrivacy.silence(exclusions: list, memory: memory, detection: .shared)
            },
            source: spy, windowEvents: BrowserWindowEvents(), outputWatch: CoreAudioOutputWatch(),
            reportsSurveyCounts: true,
            logSurvey: { say("listen \(wallTime()) recall survey: \($0.prefix(200))") }
        )
        let sound = AudioRecorder(
            context: context, chunkHandler: saved, inputs: [.system: input],
            options: AudioRecorderOptions(streams: [.system], keepsSilence: true),
            watchesSleep: false, reportsStreamCounts: true
        )
        if ProcessInfo.processInfo.environment["LISTEN_NO_SECOND"] == "1" {
            input.lock.withLock {
                input.spare = SpareCapture(id: 0, filter: .hearingNothing)
            }
        }
        for source in [frames, sound] as [any CaptureSource] {
            await source.apply(state)
            try await source.start()
        }
        var last = ("", "", "", "")
        var round = 0
        var compared = 0
        var nextCompare = Date()
        let comparing = ProcessInfo.processInfo.environment["LISTEN_COMPARE"] == "1"
        while Date().timeIntervalSince(opened) < Double(seconds) {
            try await Task.sleep(for: .seconds(1))
            round += 1
            if comparing, spy.meter.silentFor > 3, compared < 3, Date() > nextCompare {
                compared += 1
                nextCompare = Date().addingTimeInterval(35)
                let turn = compared
                Task { await compare(spy, turn) }
            }
            let now = (
                String(await frames.statusLine().prefix(110).filter { !$0.isNumber }),
                String(await sound.statusLine().prefix(160).filter { !$0.isNumber }),
                AnswerRuns.replayd(), device()
            )
            if now != last {
                say(
                    "listen \(wallTime()) status pictures: \(now.0) | sound: \(now.1) | replayd \(now.2) | \(now.3)"
                )
                last = now
            }
            if round % 120 == 0 {
                say("listen \(wallTime()) \(spy.meter.line())")
                say("listen \(wallTime()) \(saved.meter.line())")
                for line in input.statusDetails() { say("listen \(wallTime()) detail \(line.prefix(420))") }
            }
        }
        for source in [frames, sound] as [any CaptureSource] { await source.stop() }
        await sound.waitForChunkHandler()
        say("listen total ZERO at the end for \(f(spy.meter.silentFor))s")
        var used = rusage()
        getrusage(RUSAGE_SELF, &used)
        let cpu = Double(used.ru_utime.tv_sec + used.ru_stime.tv_sec)
            + Double(used.ru_utime.tv_usec + used.ru_stime.tv_usec) / 1_000_000
        say("listen total CPU \(f(cpu, 2))s")
        say("listen total \(spy.second.line())")
        say("listen total \(spy.meter.line())")
        say("listen total \(saved.meter.line())")
    }
}
