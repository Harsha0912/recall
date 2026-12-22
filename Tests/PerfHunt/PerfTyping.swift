import AVFoundation
import AppKit
import CryptoKit
import Foundation
import RecallCore
import RecallKit
import RecallServer

@testable import RecallStorage

private final class PerfSaves: @unchecked Sendable {
    private let lock = NSLock()
    private var waits: [Double] = []
    private var running = true

    init(_ database: RecallDatabase) {
        Thread.detachNewThread { [self] in
            var random = PerfRandom(state: 99)
            while lock.withLock({ running }) {
                let moment = Moment(
                    timestamp: Date(),
                    appName: "Notes",
                    bundleID: "test.Notes",
                    windowTitle: "saved while typing",
                    text: PerfText.block(&random),
                    source: .accessibility
                )
                let start = ContinuousClock.now
                try? database.moments.insert(moment)
                let took = (ContinuousClock.now - start) / .milliseconds(1)
                lock.withLock { waits.append(took) }
                usleep(100_000)
            }
        }
    }

    func stop() -> [Double] {
        lock.withLock {
            running = false
            return waits
        }
    }
}

@MainActor
struct PerfTyping {
    let folder: URL
    static let key: Duration = .milliseconds(150)

    init(_ folder: URL) { self.folder = folder }

    static func cpu() -> Double {
        var use = rusage()
        getrusage(RUSAGE_SELF, &use)
        func ms(_ time: timeval) -> Double {
            Double(time.tv_sec) * 1_000 + Double(time.tv_usec) / 1_000
        }
        return ms(use.ru_utime) + ms(use.ru_stime)
    }

    private func open() throws -> (RecallDatabase, SearchPanelController, SearchPanelModel) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let database = try Perf.open(folder)
        var state = MenuState()
        state.isDatabaseOpen = true
        let controller = SearchPanelController()
        controller.show(search: Perf.panel(database, folder), state: state) { _ in true }
        guard let model = controller.model else { fatalError("no model") }
        return (database, controller, model)
    }

    func measure() async {
        let live = PerfLive(folder)
        let sentence = [5, 80, 300, 900, 30].map { PerfText.words[$0] }.joined(separator: " ")
        var values: [String: [Double]] = [:]
        var names: [String] = []
        func note(_ name: String, _ value: Double) {
            if values[name] == nil { names.append(name) }
            values[name, default: []].append(value)
        }
        do {
            let (database, controller, model) = try open()
            _ = await live.wait { !model.items.isEmpty }
            try await Task.sleep(for: .seconds(1))
            for saving in [false, true] {
                let kind = saving ? "sentence while recording" : "sentence"
                for _ in 0..<3 {
                    model.request.query = ""
                    _ = await live.wait { model.completed == model.request }
                    try await Task.sleep(for: .milliseconds(300))
                    let saves = saving ? PerfSaves(database) : nil
                    let stalls = PerfStalls()
                    stalls.start()
                    let cpu = Self.cpu()
                    let start = ContinuousClock.now
                    var seen: Double?
                    var lists = 0
                    var last: String?
                    func look() {
                        guard let done = model.completed, !done.query.isEmpty,
                            done.query != last
                        else { return }
                        last = done.query
                        lists += 1
                        if seen == nil { seen = (ContinuousClock.now - start) / .milliseconds(1) }
                    }
                    var late = 0.0
                    for length in 1...sentence.count {
                        let due = start + Self.key * (length - 1)
                        while ContinuousClock.now < due {
                            try await Task.sleep(for: .milliseconds(5))
                            look()
                        }
                        late = max(late, (ContinuousClock.now - due) / .milliseconds(1))
                        model.request.query = String(sentence.prefix(length))
                    }
                    let settled = await live.wait {
                        look()
                        return model.completed == model.request
                    }
                    try await Task.sleep(for: .milliseconds(300))
                    let used = Self.cpu() - cpu
                    let wall = (ContinuousClock.now - start) / .milliseconds(1)
                    stalls.stop()
                    note("\(kind): last key to results", settled)
                    note("\(kind): first key to any results", seen ?? -1)
                    note("\(kind): lists shown", Double(lists))
                    note("\(kind): CPU ms", used)
                    note("\(kind): CPU percent of one core", used / wall * 100)
                    note("\(kind): longest wait for a key", late)
                    note("\(kind): longest frozen", stalls.worst)
                    note("\(kind): total frozen", stalls.late)
                    if let waits = saves?.stop() {
                        let sorted = waits.sorted()
                        note("\(kind): longest save", sorted.last ?? -1)
                        note("\(kind): middle save", sorted.isEmpty ? -1 : sorted[sorted.count / 2])
                    } else {
                        let list = model.items.map {
                            "\($0.time.timeIntervalSince1970)|\($0.snippet)|\($0.similar)"
                        }
                        let digest = SHA256.hash(data: Data(list.joined(separator: "\n").utf8))
                        let short = digest.prefix(4).map { String(format: "%02x", $0) }.joined()
                        print("OP\tsentence: final list\t0\t0\t0\t0\t\(list.count):\(short)")
                    }
                }
            }
            for name in names { live.show(name, values[name] ?? []) }
            controller.window?.close()
        } catch { print("SENTENCE failed \(error)") }
    }

    func idle(until end: Double) async throws {
        let live = PerfLive(folder)
        func note(_ name: String) {
            print(String(format: "IDLE\t%@\t%.1f MB", name as NSString, PerfMemory.now()))
        }
        note("started")
        let (_, controller, model) = try open()
        _ = await live.wait { !model.items.isEmpty }
        note("opened")
        for index in [5, 80, 300, 900, 30, 2_000] {
            model.request.query = PerfText.words[index]
            _ = await live.wait { model.completed == model.request }
        }
        note("searched")
        let search = model.search
        controller.dismiss()
        let start = ContinuousClock.now
        for seconds in [5, 30, 70, 120, 300, 600, 1_200, 1_800, 2_400, 3_000, 3_600] {
            let left = end - Date().timeIntervalSince1970
            guard Double(seconds) - (ContinuousClock.now - start) / .seconds(1) < left else { break }
            try await Task.sleep(until: start + .seconds(seconds), clock: .continuous)
            note("\(seconds) s after closing")
        }
        _ = malloc_zone_pressure_relief(nil, 0)
        note("free memory handed back")
        withExtendedLifetime(search) {}
    }

    func film(to path: String) async throws {
        let live = PerfLive(folder)
        let (_, controller, model) = try open()
        guard let window = controller.window, let view = window.contentView else { return }
        window.appearance = NSAppearance(named: .aqua)
        _ = await live.wait { !model.items.isEmpty }
        try await Task.sleep(for: .milliseconds(800))
        let camera = try PerfCamera(view: view, to: URL(fileURLWithPath: path))
        camera.start()
        try await Task.sleep(for: .milliseconds(700))
        func type(_ words: String) async throws {
            let start = ContinuousClock.now
            for length in 1...words.count {
                try await Task.sleep(until: start + Self.key * (length - 1), clock: .continuous)
                model.request.query = String(words.prefix(length))
            }
            _ = await live.wait { model.completed == model.request }
        }
        try await type("budget review with the design team")
        try await Task.sleep(for: .milliseconds(1_500))
        model.request.query = ""
        try await Task.sleep(for: .milliseconds(900))
        try await type("quarterly invoice")
        try await Task.sleep(for: .milliseconds(1_500))
        let frames = await camera.stop()
        print("FILM frames \(frames) size \(view.bounds.size)")
        window.close()
    }
}

@MainActor
final class PerfCamera {
    private let view: NSView
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let size: CGSize
    private var task: Task<Void, Never>?
    private var frames = 0

    init(view: NSView, to url: URL) throws {
        self.view = view
        size = CGSize(
            width: (view.bounds.width / 2).rounded() * 2,
            height: (view.bounds.height / 2).rounded() * 2
        )
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoWidthKey: size.width,
                AVVideoHeightKey: size.height,
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 130_000],
            ]
        )
        input.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: size.width,
                kCVPixelBufferHeightKey as String: size.height,
            ]
        )
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
    }

    func start() {
        let began = ContinuousClock.now
        task = Task { [weak self] in
            var next = began
            while !Task.isCancelled {
                guard let self else { return }
                self.capture(at: (ContinuousClock.now - began) / .milliseconds(1))
                next = max(next + .milliseconds(66), .now)
                try? await Task.sleep(until: next, clock: .continuous)
            }
        }
    }

    private func capture(at milliseconds: Double) {
        guard input.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool,
            let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return }
        view.cacheDisplay(in: view.bounds, to: picture)
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let made, let image = picture.cgImage else { return }
        CVPixelBufferLockBaseAddress(made, [])
        defer { CVPixelBufferUnlockBaseAddress(made, []) }
        guard
            let context = CGContext(
                data: CVPixelBufferGetBaseAddress(made),
                width: Int(size.width),
                height: Int(size.height),
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(made),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue
            )
        else { return }
        context.setFillColor(CGColor(gray: 0.96, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: size))
        let time = CMTime(value: Int64(milliseconds), timescale: 1_000)
        if adaptor.append(made, withPresentationTime: time) { frames += 1 }
    }

    func stop() async -> Int {
        task?.cancel()
        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error { print("FILM error \(error)") }
        return frames
    }
}
