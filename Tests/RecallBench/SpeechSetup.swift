import CryptoKit
import Darwin
import Foundation
import RecallAudio

struct SpeechSetup: Codable {
    struct Sentence: Codable {
        let text: String
        let lines: Int
    }

    struct Line: Codable {
        let voice: String
        let text: String
        let pause: Double
    }

    struct Invalid: Error, CustomStringConvertible {
        let description: String
    }

    let voice: String
    let sentences: [Sentence]
    let soundSeed: UInt64
    let noiseSeed: UInt64
    let talkPause: [Double]
    let conversationPause: [Double]
    let wordLines: [Line]
    let wordSeed: UInt64

    static func read(from work: URL) throws -> SpeechSetup {
        let data = try Data(contentsOf: work.appendingPathComponent("setup.json"))
        let setup = try JSONDecoder().decode(SpeechSetup.self, from: data)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let used = try encoder.encode(setup)
        let given = try JSONSerialization.jsonObject(with: data) as? NSDictionary
        guard try given == JSONSerialization.jsonObject(with: used) as? NSDictionary else {
            throw Invalid(description: "setup.json has a value this program does not know")
        }
        guard setup.sentences.count >= 5,
            setup.sentences.allSatisfy({ $0.text.count > 1 && (1...2).contains($0.lines) }),
            setup.sentences.contains(where: { $0.lines == 2 })
        else { throw Invalid(description: "sentences need text and one or two lines") }
        for pause in [setup.talkPause, setup.conversationPause] {
            guard pause.count == 2, pause[0] >= 0, pause[0] < pause[1], pause[1] <= 60 else {
                throw Invalid(description: "a pause needs a shortest and a longest value")
            }
        }
        guard setup.wordLines.count >= 10,
            Set(setup.wordLines.map(\.voice)).count >= 2,
            setup.wordLines.allSatisfy({ $0.text.count > 1 && (0...60).contains($0.pause) })
        else { throw Invalid(description: "wordLines need ten lines and two voices") }
        guard !setup.spoken.contains(where: { $0.text.hasPrefix("-") }) else {
            throw Invalid(description: "a sentence cannot start with a dash")
        }
        print("SETUP " + String(decoding: used, as: UTF8.self))
        return setup
    }

    private var spoken: [(voice: String, text: String)] {
        sentences.map { (voice, $0.text) } + wordLines.map { ($0.voice, $0.text) }
    }

    func makeVoices(in work: URL) throws {
        let known = Set(try Self.say(["-v", "?"]).split(separator: "\n").map(Self.voiceName))
        try FileManager.default.createDirectory(
            at: work.appendingPathComponent("voices"),
            withIntermediateDirectories: true
        )
        for (voice, text) in spoken {
            guard known.contains(where: { $0 == voice || $0.hasPrefix(voice + " (") }) else {
                throw Invalid(description: "no voice called \(voice) on this Mac")
            }
            let file = Self.file(of: text, by: voice, in: work)
            _ = try Self.say([
                "-v", voice, "--file-format=WAVE", "--data-format=LEF32@16000", "-o", file.path,
                text,
            ])
            guard try !AudioFileReader.samples(from: file).isEmpty else {
                throw Invalid(description: "an empty voice file")
            }
        }
        print("DONE voices \(Set(spoken.map { "\($0.voice) \($0.text)" }).count)")
    }

    static func samples(of text: String, by voice: String, in work: URL) throws -> [Float] {
        let file = file(of: text, by: voice, in: work)
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw Invalid(description: "a voice file is missing, run speech-voices first")
        }
        return try AudioFileReader.samples(from: file)
    }

    private static func file(of text: String, by voice: String, in work: URL) -> URL {
        let digest = SHA256.hash(data: Data("\(voice)\n\(text)".utf8))
        let name = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return work.appendingPathComponent("voices/\(name).wav")
    }

    private static func voiceName(_ line: Substring) -> String {
        guard let language = line.range(of: " +[a-z]{2,3}_[A-Z0-9]+ ", options: .regularExpression)
        else { return String(line) }
        return String(line[..<language.lowerBound])
    }

    private static func say(_ arguments: [String]) throws -> String {
        let say = Process()
        let output = Pipe()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = arguments
        say.standardOutput = output
        try say.run()
        let text = String(
            decoding: output.fileHandleForReading.readDataToEndOfFile(),
            as: UTF8.self
        )
        say.waitUntilExit()
        guard say.terminationStatus == 0 else { throw Invalid(description: "say failed") }
        return text
    }
}

enum SpeechFolder {
    static func useModels(_ names: [String], from work: URL) throws {
        let files = FileManager.default
        let support = try files.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ).resolvingSymlinksInPath()
        guard support.path.hasPrefix(work.resolvingSymlinksInPath().path + "/") else {
            throw SpeechSetup.Invalid(description: "the home folder has to be in the work folder")
        }
        let folder = support.appendingPathComponent("FluidAudio/Models")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in names {
            let model = folder.appendingPathComponent(name)
            guard !files.fileExists(atPath: model.path) else { continue }
            try files.copyItem(at: work.appendingPathComponent("models/\(name)"), to: model)
        }
    }

    static func history(in work: URL) -> URL {
        work.appendingPathComponent("histories/\(UUID().uuidString)")
    }

    static func waitUntilLoaded(_ check: SileroSpeechCheck) async throws {
        let quiet = [Float](repeating: 0, count: check.windowSamples)
        for _ in 0..<240 {
            if await check.verdict(on: quiet) != .unknown { return }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw SpeechSetup.Invalid(description: "the speech check did not load")
    }

    static func memory() -> (now: Double, highest: Double, written: Double) {
        var info = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        guard status == 0 else { return (.nan, .nan, .nan) }
        return (
            Double(info.ri_phys_footprint + info.ri_neural_footprint) / 1_000_000,
            Double(info.ri_lifetime_max_phys_footprint + info.ri_lifetime_max_neural_footprint)
                / 1_000_000,
            Double(info.ri_logical_writes) / 1_000_000
        )
    }

    static func peaks() -> (own: Double, neural: Double) {
        var info = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        guard status == 0 else { return (.nan, .nan) }
        return (
            Double(info.ri_lifetime_max_phys_footprint) / 1_000_000,
            Double(info.ri_lifetime_max_neural_footprint) / 1_000_000
        )
    }
}
