import CoreGraphics
import CoreML
import CoreText
import CryptoKit
import FluidAudio
import Foundation
import RecallCore
import RecallEmbeddings
import Vision

@testable import RecallAudio
@testable import RecallKit
@testable import RecallScreen
@testable import RecallStorage

enum LightRuns {
    typealias SoundStream = RecallCore.AudioStream

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    static func wrongWords(_ heard: [String], _ truth: [String]) -> Int {
        var row = Array(0...heard.count)
        for (i, word) in truth.enumerated() {
            var corner = row[0]
            row[0] = i + 1
            for (j, other) in heard.enumerated() {
                let next = min(row[j] + 1, row[j + 1] + 1, corner + (word == other ? 0 : 1))
                corner = row[j + 1]
                row[j + 1] = next
            }
        }
        return row[heard.count]
    }

    static func truth(_ files: [String]) throws -> [String] {
        try files.flatMap { file in
            let folder = (file as NSString).deletingLastPathComponent
            let name = "t" + ((file as NSString).lastPathComponent as NSString).deletingPathExtension.dropFirst()
            return words(try String(contentsOfFile: "\(folder)/\(name).txt", encoding: .utf8))
        }
    }

    static func clips(_ voice: [Float], longest: Double, earliest: Double) -> [AudioChunk] {
        var rules = ChunkingRules.standard
        rules.maximumLength = longest
        rules.earliestCut = earliest
        var chunker = AudioChunker(stream: .mic, rules: rules)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var found: [AudioChunk] = []
        for at in stride(from: 0, to: voice.count, by: 1_600) {
            found += chunker.append(
                Array(voice[at..<min(at + 1_600, voice.count)]),
                startingAt: start.addingTimeInterval(Double(at) / 16_000)
            )
        }
        return found + [chunker.finish()].compactMap { $0 }
    }

    static func report(_ name: String, before: Usage, peak: Double, wall: Double, per: Double, _ rest: String) async throws {
        let done = Usage.of()
        try await Task.sleep(for: .seconds(8))
        let later = Usage.of()
        say(
            "\(name): before_MB \(f(before.footprint)) peak_MB \(f(peak)) settled_MB \(f(later.footprint)) "
                + "cpu_s \(f(done.cpu - before.cpu, 2)) cpu_ms_each \(f((done.cpu - before.cpu) * 1_000 / per, 1)) "
                + "wall_ms_each \(f(wall * 1_000 / per, 1)) \(rest)"
        )
    }

    static func devices() {
        let all = MLComputeDevice.allComputeDevices.map { device -> String in
            switch device {
            case .cpu: "cpu"
            case .gpu: "gpu"
            case .neuralEngine: "ane"
            @unknown default: "other"
            }
        }
        say("devices \(all.joined(separator: " ")) memory_GB \(ProcessInfo.processInfo.physicalMemory >> 30) tier \(HardwareTier.current())")
    }

    static func speech(_ at: Int, longest: Double, earliest: Double, files: [String]) async throws {
        let voice = try AudioRuns.speech(files)
        let truth = try Self.truth(files)
        let clips = Self.clips(voice, longest: longest, earliest: earliest)
        let models = try await AsrModels.downloadAndLoad(version: .v2)
        let manager = AsrManager(
            config: ASRConfig(
                tdtConfig: TdtConfig(blankId: AsrModelVersion.v2.blankId),
                encoderHiddenSize: AsrModelVersion.v2.encoderHiddenSize,
                parallelChunkConcurrency: at
            )
        )
        try await manager.loadModels(models)
        let before = Usage.of()
        let watch = PeakWatch()
        let start = Date()
        var text = ""
        var exact = ""
        var slowest = 0.0
        for clip in clips {
            let began = Date()
            var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
            let result = try await manager.transcribe(clip.samples, decoderState: &state)
            text += " " + result.text
            for word in buildWordTimings(from: result.tokenTimings ?? []) {
                exact += "\(word.word)|\(word.startTime)|\(word.endTime)\n"
            }
            slowest = max(slowest, Date().timeIntervalSince(began))
        }
        let wall = Date().timeIntervalSince(start)
        let peak = watch.take()
        watch.stop()
        let heard = words(text)
        try await report(
            "words at_once \(at) longest \(f(longest)) earliest \(f(earliest))", before: before, peak: peak,
            wall: wall, per: Double(voice.count) / 16_000,
            "slowest_clip_ms \(f(slowest * 1_000, 0)) clips \(clips.map { Int($0.duration.rounded()) }) "
                + "wrong \(wrongWords(heard, truth)) of \(truth.count) digest \(digest(exact))"
        )
    }

    static func engine(files: [String]) async throws {
        let voice = try AudioRuns.speech(files)
        let truth = try Self.truth(files)
        let clips = Self.clips(voice, longest: 30, earliest: 20)
        let engine = SpeechModels.engine(for: .light)
        try await engine.prepare()
        let before = Usage.of()
        let watch = PeakWatch()
        let start = Date()
        var text = ""
        var exact = ""
        for clip in clips {
            for piece in try await engine.transcribe(samples: clip.samples) {
                text += " " + piece.text
                exact += "\(piece.start)|\(piece.end)|\(piece.text)\n"
            }
        }
        let wall = Date().timeIntervalSince(start)
        let peak = watch.take()
        watch.stop()
        try await report(
            "shipped_words", before: before, peak: peak, wall: wall, per: Double(voice.count) / 16_000,
            "clips \(clips.count) wrong \(wrongWords(words(text), truth)) of \(truth.count) digest \(digest(exact))"
        )
        withExtendedLifetime(engine) {}
    }

    static func check(files: [String]) async throws {
        let clips = Self.clips(try AudioRuns.speech(files), longest: 30, earliest: 20)
        let check = SileroSpeechCheck()
        _ = await check.verdict(on: clips[0].samples)
        let before = Usage.of()
        let watch = PeakWatch()
        let start = Date()
        var said = ""
        for clip in clips { said += "\(await check.verdict(on: clip.samples)) " }
        let wall = Date().timeIntervalSince(start)
        let peak = watch.take()
        watch.stop()
        let seconds = clips.reduce(0) { $0 + $1.duration }
        try await report("speech_check", before: before, peak: peak, wall: wall, per: seconds, "digest \(digest(said))")
        withExtendedLifetime(check) {}
    }

    private struct Speakers: @unchecked Sendable { let manager: DiarizerManager }

    static func speakers(_ how: String, files: [String]) async throws {
        let clips = Self.clips(try AudioRuns.speech(files), longest: 30, earliest: 20)
        let empty = Usage.of()
        var turns: [([Float]) async throws -> String] = []
        if how == "shared" {
            let models = try await DiarizerModels.downloadIfNeeded()
            for _ in 0..<2 {
                let manager = DiarizerManager(config: .default)
                manager.initialize(models: models)
                let held = Speakers(manager: manager)
                turns.append { samples in
                    try held.manager.performCompleteDiarization(samples, sampleRate: 16_000).segments
                        .map { "\($0.speakerId)|\($0.startTimeSeconds)|\($0.endTimeSeconds)" }.joined(separator: "\n")
                }
            }
        } else {
            for _ in 0..<(how == "one" ? 1 : 2) {
                let diarizer = SpeechModels.liveDiarizer()
                try await diarizer.prepare()
                turns.append { samples in
                    try await diarizer.speakerTurns(samples: samples)
                        .map { "\($0.speakerID)|\($0.start)|\($0.end)" }.joined(separator: "\n")
                }
            }
        }
        let before = Usage.of()
        let watch = PeakWatch()
        let start = Date()
        var said: [String] = Array(repeating: "", count: turns.count)
        for clip in clips {
            for (index, turn) in turns.enumerated() { said[index] += try await turn(clip.samples) + "\n" }
        }
        let wall = Date().timeIntervalSince(start)
        let peak = watch.take()
        watch.stop()
        let seconds = clips.reduce(0) { $0 + $1.duration } * Double(turns.count)
        try await report(
            "speakers \(how)", before: before, peak: peak, wall: wall, per: seconds,
            "empty_MB \(f(empty.footprint)) lines \(said.map { $0.split(separator: "\n").count }) digest \(said.map(digest))"
        )
        withExtendedLifetime(turns) {}
    }

    static let vocabulary = """
        budget launch invoice contract travel schedule hiring notes customer survey approved question
        postponed meeting review design search window folder project report revenue forecast delivery
        warehouse payment receipt station weather garden kitchen language history science engine bridge
        """.split { $0.isWhitespace }.map(String.init)

    static func picture(_ serial: Int, width: Int, height: Int) -> (CGImage, [String]) {
        var random = Seeded(state: UInt64(serial + 11))
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        let dark = serial % 2 == 1
        context.setFillColor(CGColor(gray: dark ? 0.12 : 0.98, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Helvetica" as CFString, 13, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: dark ? 0.9 : 0.1, alpha: 1),
        ]
        var shown: [String] = []
        for y in stride(from: height - 40, to: 20, by: -22) {
            let line = (0..<12).map { _ in vocabulary[Int(random.next() % UInt64(vocabulary.count))] }
            shown += line
            context.textPosition = CGPoint(x: 30, y: y)
            CTLineDraw(
                CTLineCreateWithAttributedString(
                    NSAttributedString(string: line.joined(separator: " "), attributes: attributes)
                ), context
            )
        }
        return (context.makeImage()!, shown)
    }

    static func read(_ image: CGImage, _ how: String) throws -> String {
        switch how {
        case "shipped": return try OCRTextReader.text(in: image)
        case "pool": return try autoreleasepool { try OCRTextReader.text(in: image) }
        default:
            return try autoreleasepool {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = how == "fast" ? .fast : .accurate
                request.usesLanguageCorrection = false
                if how == "english" {
                    request.automaticallyDetectsLanguage = false
                    request.recognitionLanguages = ["en-US"]
                }
                if how == "minimum" { request.minimumTextHeight = 0.008 }
                try VNImageRequestHandler(cgImage: image).perform([request])
                return (request.results ?? []).sorted { $0.boundingBox.maxY > $1.boundingBox.maxY }
                    .compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            }
        }
    }

    static func ocr(_ how: String, reads: Int, width: Int, height: Int) async throws {
        let first = picture(0, width: width, height: height)
        let empty = Usage.of()
        let queue = DispatchQueue(label: "perf.ocr", qos: .utility)
        func once(_ image: CGImage) async throws -> String {
            nonisolated(unsafe) let picture = image
            return try await withCheckedThrowingContinuation { done in
                queue.async { done.resume(with: Result { try read(picture, how) }) }
            }
        }
        let began = Date()
        _ = try await once(first.0)
        let cold = Date().timeIntervalSince(began)
        let before = Usage.of()
        let watch = PeakWatch()
        var wall = 0.0
        var cpu = 0.0
        var right = 0
        var shown = 0
        var all = ""
        for serial in 1...reads {
            let (image, truth) = picture(serial, width: width, height: height)
            let start = Date()
            let used = Usage.of().cpu
            let text = try await once(image)
            wall += Date().timeIntervalSince(start)
            cpu += Usage.of().cpu - used
            all += text
            var left = Dictionary(words(text).map { ($0, 1) }, uniquingKeysWith: +)
            for word in truth where (left[word] ?? 0) > 0 {
                left[word]! -= 1
                right += 1
            }
            shown += truth.count
        }
        let peak = watch.take()
        watch.stop()
        try await report(
            "ocr \(how) \(width)x\(height)", before: before, peak: peak, wall: wall, per: Double(reads),
            "read_cpu_ms \(f(cpu * 1_000 / Double(reads))) empty_MB \(f(empty.footprint)) cold_ms \(f(cold * 1_000, 0)) "
                + "right \(right) of \(shown) digest \(digest(all))"
        )
    }

    static func ocrOnce(reads: Int, width: Int, height: Int) async throws {
        let pictures = (1...reads).map { picture($0, width: width, height: height).0 }
        let before = Usage.of()
        let start = Date()
        var walls: [String] = []
        for image in pictures {
            let began = Date()
            _ = try read(image, "shipped")
            walls.append(f(Date().timeIntervalSince(began) * 1_000, 0))
        }
        let after = Usage.of()
        say(
            "ocr_process reads \(reads) \(width)x\(height): cpu_ms \(f((after.cpu - before.cpu) * 1_000, 0)) launch_cpu_ms \(f(before.cpu * 1_000, 0)) "
                + "wall_ms \(f(Date().timeIntervalSince(start) * 1_000, 0)) each \(walls) peak_MB \(f(after.lifetimePeak)) MB \(f(after.footprint))"
        )
    }

    static func ocrIdle() async throws {
        for serial in 1...20 { _ = try read(picture(serial, width: 1_470, height: 956).0, "shipped") }
        var line = ["0:\(f(Usage.of().footprint, 0))/\(f(inUse(), 0))"]
        for wait in [10, 20, 30, 60, 60] {
            try await Task.sleep(for: .seconds(Double(wait)))
            line.append("+\(wait):\(f(Usage.of().footprint, 0))/\(f(inUse(), 0))")
        }
        say("ocr_idle MB/in_use \(line.joined(separator: " "))")
    }

    static func hog(_ megabytes: Int) {
        let count = megabytes << 17
        let place = UnsafeMutablePointer<UInt64>.allocate(capacity: count)
        var random = Seeded(state: 3)
        for index in 0..<count { place[index] = random.next() }
        say("hog holds \(megabytes) MB")
        var sum: UInt64 = 0
        while true {
            for index in stride(from: 0, to: count, by: 2_048) { sum &+= place[index]; place[index] = sum }
        }
    }

    static func call(minutes: Double, speed: Double, files: [String]) async throws {
        let folder = try scratch("call")
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = try VideoRuns.context(folder, tier: .light)
        let handler = TranscribingChunkHandler(context: context)
        let inputs: [SoundStream: PushInput] = [.mic: PushInput(), .system: PushInput()]
        let recorder = AudioRecorder(
            context: context, chunkHandler: handler, inputs: inputs, options: AudioRecorderOptions(),
            watchesSleep: false, speechCheck: SileroSpeechCheck()
        )
        let worker = WorkerEmbeddingEngine(
            model: EmbeddingModel.forTier(.light),
            launch: .recallIndexWorker(executable: EmbeddingWorkerLaunch.recallBeside()!, tier: .light)
        )
        let indexer = EmbeddingIndexer(database: context.database, engine: worker, battery: .never)
        let voice = try AudioRuns.speech(files)
        try await recorder.start()
        await recorder.apply(RecordingState(callMode: true))
        try await indexer.start()
        let before = Usage.of()
        let watch = PeakWatch()
        let blocks = Int(minutes * 120)
        let origin = Date().addingTimeInterval(-minutes * 60 - 120)
        let began = ContinuousClock.now
        var mostWaiting = 0
        var highest = 0.0
        var middle: [Double] = []
        for block in 0..<blocks {
            for (index, stream) in [SoundStream.mic, .system].enumerated() {
                let from = block * 8_000 + index * voice.count / 2
                let samples = (0..<8_000).map { voice[(from + $0) % voice.count] }
                inputs[stream]?.push(samples, at: origin.addingTimeInterval(Double(block) * 0.5))
            }
            mostWaiting = max(mostWaiting, await handler.pipeline.queuedCount())
            if block % Int(60 * speed) == 0 {
                let now = Usage.of()
                middle.append(now.footprint)
                highest = max(highest, watch.take())
                let helper = Usage.of(await worker.workerProcessIdentifier ?? 0)
                say(
                    "call x\(f(speed)) at \(f(Double(block) / 120)) min: MB \(f(now.footprint)) cpu_s \(f(now.cpu - before.cpu, 2)) "
                        + "helper_MB \(f(helper.footprint)) helper_cpu_s \(f(helper.cpu, 2)) \(await handler.pipeline.statusLine())"
                )
            }
            try await Task.sleep(until: began + .seconds(Double(block + 1) * 0.5 / speed), clock: .continuous)
        }
        let spoken = Date()
        let ended = Usage.of()
        await recorder.apply(RecordingState(paused: false, callMode: false))
        try await Task.sleep(for: .milliseconds(300))
        await recorder.stop()
        await handler.pipeline.catchUp()
        await handler.pipeline.waitUntilIdle()
        let drained = Date().timeIntervalSince(spoken)
        highest = max(highest, watch.take())
        let rows = try context.database.transcripts.segments(from: .distantPast, to: .distantFuture)
        let saved = try context.database.audioSegments.segments(from: .distantPast, to: .distantFuture)
        try await Task.sleep(for: .seconds(35))
        let later = Usage.of()
        let helper = Usage.of(await worker.workerProcessIdentifier ?? 0)
        let heard = [SoundStream.mic, .system].map { stream in
            rows.filter { $0.stream == stream }.sorted { $0.startedAt < $1.startedAt }.map(\.text).joined(separator: " ")
        }
        say(
            "call_end x\(f(speed)) minutes \(f(minutes)): middle_MB \(f(middle.sorted()[middle.count / 2])) peak_MB \(f(highest)) settled_MB \(f(later.footprint)) "
                + "cpu_s \(f(ended.cpu - before.cpu, 2)) cpu_percent_of_core \(f((ended.cpu - before.cpu) / (minutes * 60) * 100, 2)) "
                + "helper_MB \(f(helper.footprint)) helper_cpu_s \(f(helper.cpu, 2)) most_waiting \(mostWaiting) drained_s \(f(drained)) "
                + "saved \(saved.count) rows \(rows.count) words \(heard.map { words($0).count }) digest \(heard.map(digest)) | \(await handler.pipeline.statusLine()) | \(await indexer.statusLine())"
        )
        watch.stop()
        await indexer.stop()
    }

    static func breakdown(_ when: String) throws {
        guard ProcessInfo.processInfo.environment["PERF_BREAKDOWN"] != nil else { return }
        let tool = Process()
        let pipe = Pipe()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/footprint")
        tool.arguments = ["\(getpid())"]
        tool.standardOutput = pipe
        tool.standardError = pipe
        try tool.run()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        tool.waitUntilExit()
        for line in text.split(separator: "\n").prefix(34) { say("breakdown \(when) \(line)") }
    }

    static func peaks(minutes: Double, speed: Double, sides: Int, files: [String]) async throws {
        let folder = try scratch("peaks")
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = try VideoRuns.context(folder, tier: .light)
        let handler = TranscribingChunkHandler(context: context)
        let inputs: [SoundStream: PushInput] = [.mic: PushInput(), .system: PushInput()]
        let recorder = AudioRecorder(
            context: context, chunkHandler: handler, inputs: inputs, options: AudioRecorderOptions(),
            watchesSleep: false, speechCheck: SileroSpeechCheck()
        )
        let voice = try AudioRuns.speech(files)
        try await recorder.start()
        await recorder.apply(RecordingState(callMode: true))
        let name = "peaks windows \(ProcessInfo.processInfo.environment["PERF_WINDOWS"] ?? "1") sides \(sides) x\(f(speed, 0))"
        let idle = Usage.of().footprint
        try breakdown("before")
        let usable = Usage.resetInterval()
        let blocks = Int(minutes * 120 * speed)
        let origin = Date().addingTimeInterval(-minutes * speed * 60 - 120)
        let began = ContinuousClock.now
        var meter: [Double] = []
        var exact: [Double] = []
        var lastReading = began
        let streams: [SoundStream] = sides == 1 ? [.system] : [.mic, .system]
        for block in 0..<blocks {
            for (index, stream) in streams.enumerated() {
                let from = block * 8_000 + index * voice.count / 2
                inputs[stream]?.push(
                    (0..<8_000).map { voice[(from + $0) % voice.count] },
                    at: origin.addingTimeInterval(Double(block) * 0.5)
                )
            }
            if ContinuousClock.now - lastReading >= .seconds(5) {
                meter.append(Usage.of().footprint)
                lastReading = .now
            }
            if block % 60 == 59 {
                exact.append(Usage.of().intervalPeak)
                Usage.resetInterval()
            }
            try await Task.sleep(until: began + .seconds(Double(block + 1) * 0.5 / speed), clock: .continuous)
        }
        await recorder.apply(RecordingState(paused: false, callMode: false))
        try await Task.sleep(for: .milliseconds(300))
        await recorder.stop()
        await handler.pipeline.catchUp()
        await handler.pipeline.waitUntilIdle()
        let over = Usage.of()
        let tenth = max(1, exact.count / 10)
        var growth: [String] = []
        for from in stride(from: 0, to: exact.count, by: tenth) {
            let part = exact[from..<min(exact.count, from + tenth)]
            growth.append(f(part.max() ?? 0, 0))
        }
        let step = max(1, meter.count / 10)
        var floor: [String] = []
        for from in stride(from: 0, to: meter.count, by: step) {
            let part = meter[from..<min(meter.count, from + step)]
            floor.append(f(part.min() ?? 0, 0))
        }
        let status = await handler.pipeline.statusLine()
        let exactOver = exact.filter { $0 > 200 }.count
        let meterOver = meter.filter { $0 > 200 }.count
        say("\(name) call_minutes \(f(minutes * speed, 0)) counter_works \(usable) idle_MB \(f(idle)) lifetime_peak \(f(over.lifetimePeak)) | \(status)")
        say("\(name) exact_each_30s \(spread(exact, 0)) over_200 \(exactOver) of \(exact.count)")
        say("\(name) read_every_5s \(spread(meter, 0)) over_200 \(meterOver) of \(meter.count)")
        say("\(name) highest_by_tenth \(growth) lowest_by_tenth \(floor)")
        let five = 60
        var hours: [String] = []
        for from in stride(from: 0, to: meter.count - five + 1, by: five) {
            hours.append(f(meter[from..<(from + five)].max() ?? 0, 0))
        }
        say("\(name) highest_a_5s_meter_sees_in_each_5_minutes \(hours)")
        var after = ["0s:\(f(over.footprint, 0))/\(f(inUse(), 0))"]
        var waited = 0
        for at in minutes < 5 ? [10] : [10, 30, 60, 120, 300] {
            try await Task.sleep(for: .seconds(at - waited))
            waited = at
            after.append("\(at)s:\(f(Usage.of().footprint, 0))/\(f(inUse(), 0))")
        }
        try breakdown("after")
        malloc_zone_pressure_relief(nil, 0)
        after.append("spare_given_back:\(f(Usage.of().footprint, 0))/\(f(inUse(), 0))")
        let sum = try context.database.transcripts.segments(from: .distantPast, to: .distantFuture)
        say("\(name) after_call MB/in_use \(after.joined(separator: " ")) rows \(sum.count) words \(words(sum.map(\.text).joined(separator: " ")).count)")
    }

    static func inUse() -> Double {
        var zone = malloc_statistics_t()
        malloc_zone_statistics(nil, &zone)
        return Double(zone.size_in_use) / 1_048_576
    }

    actor Drained {
        private var manager: DiarizerManager?
        func turns(_ samples: [Float]) async throws -> String {
            if manager == nil {
                let models = try await DiarizerModels.downloadIfNeeded()
                let fresh = DiarizerManager(config: .default)
                fresh.initialize(models: models)
                manager = fresh
            }
            let held = manager!
            return try autoreleasepool {
                try held.performCompleteDiarization(samples, sampleRate: 16_000).segments
                    .map { "\($0.speakerId)|\(TimeInterval($0.startTimeSeconds))|\(TimeInterval($0.endTimeSeconds))" }
                    .joined(separator: "\n")
            }
        }
    }

    static func grow(_ how: String, count: Int, gap: Double, files: [String]) async throws {
        let clips = clips(try AudioRuns.speech(files), longest: 30, earliest: 20)
        let shipped = SpeechModels.liveDiarizer()
        let drained = Drained()
        let engine = SpeechModels.engine(for: .light)
        func use(_ samples: [Float]) async throws -> String {
            switch how {
            case "shipped":
                return try await shipped.speakerTurns(samples: samples)
                    .map { "\($0.speakerID)|\($0.start)|\($0.end)" }.joined(separator: "\n")
            case "drained": return try await drained.turns(samples)
            default: return try await engine.transcribe(samples: samples).map(\.text).joined()
            }
        }
        var line: [String] = []
        var all = ""
        var cpu = 0.0
        for index in 0..<count {
            let used = Usage.of().cpu
            all += try await use(clips[index % clips.count].samples)
            cpu += Usage.of().cpu - used
            if gap > 0 { try await Task.sleep(for: .seconds(gap)) }
            if [0, 4, 9, 19, 39, 59, 79, 119, 159, 199, 239].contains(index) || index == count - 1 {
                line.append("\(index + 1):\(f(Usage.of().footprint, 0))/\(f(inUse(), 0))")
            }
        }
        for wait in [10, 30] {
            try await Task.sleep(for: .seconds(Double(wait)))
            line.append("rest\(wait):\(f(Usage.of().footprint, 0))/\(f(inUse(), 0))")
        }
        say("grow \(how) gap \(f(gap)) MB/in_use after clips \(line.joined(separator: " ")) cpu_s \(f(cpu, 2)) digest \(digest(all))")
    }

    static func backlog(count: Int, files: [String]) async throws {
        let folder = try scratch("backlog")
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = try VideoRuns.context(folder, tier: .light)
        let clips = clips(try AudioRuns.speech(files), longest: 30, earliest: 20)
        let saver = AudioSegmentSaver(
            database: context.database, mediaFiles: context.mediaFiles, workFolder: folder.appendingPathComponent("work")
        )
        let start = Date().addingTimeInterval(-86_400)
        for index in 0..<count {
            let clip = clips[index % clips.count]
            _ = try saver.save(
                AudioChunk(stream: index % 2 == 0 ? .mic : .system, startedAt: start.addingTimeInterval(Double(index) * 40), samples: clip.samples)
            )
        }
        let before = Usage.of()
        let pipeline = TranscribingChunkHandler(context: context).pipeline
        let watch = Task.detached { () -> [Double] in
            var seen: [Double] = []
            while !Task.isCancelled {
                seen.append(Usage.of().footprint)
                try? await Task.sleep(for: .milliseconds(500))
            }
            return seen
        }
        let began = Date()
        await pipeline.catchUp()
        await pipeline.waitUntilIdle()
        let took = Date().timeIntervalSince(began)
        let held = inUse()
        let done = Usage.of()
        watch.cancel()
        let seen = await watch.value
        try await Task.sleep(for: .seconds(30))
        let rows = try context.database.transcripts.segments(from: .distantPast, to: .distantFuture)
        let all = rows.sorted { ($0.startedAt, $0.text) < ($1.startedAt, $1.text) }
            .map { "\($0.text)|\($0.speaker ?? "")|\($0.startedAt.timeIntervalSince(start))" }.joined(separator: "\n")
        let sorted = rows.sorted { ($0.stream.rawValue, $0.startedAt, $0.endedAt, $0.text) < ($1.stream.rawValue, $1.startedAt, $1.endedAt, $1.text) }
        let lines = sorted.map { "\($0.stream.rawValue)|\(f($0.startedAt.timeIntervalSince(start), 3))|\(f($0.endedAt.timeIntervalSince(start), 3))|\($0.speaker ?? "")|\($0.text)" }
        if let place = ProcessInfo.processInfo.environment["PERF_ROWS"] {
            try lines.joined(separator: "\n").write(toFile: place, atomically: true, encoding: .utf8)
        }
        say("backlog_parts words \(digest(sorted.map(\.text).joined(separator: "\n"))) times \(digest(sorted.map { "\($0.startedAt.timeIntervalSince(start))|\($0.endedAt.timeIntervalSince(start))" }.joined(separator: "\n"))) speakers \(digest(sorted.map { $0.speaker ?? "" }.joined(separator: "\n")))")
        let steps = stride(from: 0, to: seen.count, by: max(1, seen.count / 10)).map { f(seen[$0], 0) }
        say(
            "backlog clips \(count): before_MB \(f(before.footprint)) highest_MB \(f(seen.max() ?? 0)) held_at_end_MB \(f(held)) rest30_MB \(f(Usage.of().footprint)) "
                + "over_time \(steps) took_s \(f(took)) cpu_s \(f(done.cpu - before.cpu, 1)) rows \(rows.count) digest \(digest(all)) | \(await pipeline.statusLine())"
        )
    }

    static func run(_ words: [String]) async throws {
        let files = words.filter { $0.hasSuffix(".aiff") }
        func value(_ index: Int, _ fallback: Double) -> Double {
            words.count > index ? Double(words[index]) ?? fallback : fallback
        }
        switch words[0] {
        case "devices": devices()
        case "words": try await speech(Int(value(1, 4)), longest: value(2, 30), earliest: value(3, 20), files: files)
        case "engine": try await engine(files: files)
        case "check": try await check(files: files)
        case "speakers": try await speakers(words[1], files: files)
        case "ocr": try await ocr(words[1], reads: Int(value(2, 20)), width: Int(value(3, 1_470)), height: Int(value(4, 956)))
        case "grow": try await grow(words[1], count: Int(value(2, 40)), gap: value(3, 0), files: files)
        case "ocronce": try await ocrOnce(reads: Int(value(1, 1)), width: Int(value(2, 1_470)), height: Int(value(3, 956)))
        case "ocridle": try await ocrIdle()
        case "backlog": try await backlog(count: Int(value(1, 40)), files: files)
        case "changed": try ChangedPart.run(words[1], steps: Int(value(2, 21)))
        case "hog": hog(Int(value(1, 6_000)))
        case "peaks": try await peaks(minutes: value(1, 30), speed: value(2, 1), sides: Int(value(3, 1)), files: files)
        case "call": try await call(minutes: value(1, 6), speed: value(2, 1), files: files)
        default: throw CocoaError(.featureUnsupported)
        }
    }
}
