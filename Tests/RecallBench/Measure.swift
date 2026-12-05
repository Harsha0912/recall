import Darwin
import Foundation

struct Measurement {
    var name: String
    var calls: Int
    var wallSeconds: Double
    var cpuSeconds: Double

    var wallMilliseconds: Double { wallSeconds * 1_000 / Double(calls) }
    var cpuMilliseconds: Double { cpuSeconds * 1_000 / Double(calls) }

    func line(perSecond rate: Double?, rateLabel: String) -> String {
        var text = String(
            format: "%-58@ %9.3f ms wall  %9.3f ms cpu",
            name as NSString,
            wallMilliseconds,
            cpuMilliseconds
        )
        if let rate {
            let percent = cpuMilliseconds * rate / 10
            text += String(format: "  %7.3f %% core at %@", percent, rateLabel)
        }
        return text
    }
}

enum Clock {
    static func processCPU() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
        let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
        return user + system
    }

    static func wall() -> Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1e9
    }
}

func measure(_ name: String, calls: Int, warmup: Int = 2, _ body: () throws -> Void) rethrows
    -> Measurement
{
    for _ in 0..<warmup {
        try body()
    }
    let wallStart = Clock.wall()
    let cpuStart = Clock.processCPU()
    for _ in 0..<calls {
        try body()
    }
    return Measurement(
        name: name,
        calls: calls,
        wallSeconds: Clock.wall() - wallStart,
        cpuSeconds: Clock.processCPU() - cpuStart
    )
}

func measureAsync(_ name: String, calls: Int, _ body: () async throws -> Void) async rethrows
    -> Measurement
{
    let wallStart = Clock.wall()
    let cpuStart = Clock.processCPU()
    for _ in 0..<calls {
        try await body()
    }
    return Measurement(
        name: name,
        calls: calls,
        wallSeconds: Clock.wall() - wallStart,
        cpuSeconds: Clock.processCPU() - cpuStart
    )
}

func report(_ measurement: Measurement, every seconds: Double?) {
    let rate = seconds.map { 1 / $0 }
    let label = seconds.map {
        $0 >= 1 ? String(format: "1/%.0fs", $0) : String(format: "%.0f/s", 1 / $0)
    }
    print(measurement.line(perSecond: rate, rateLabel: label ?? ""))
}

struct SeededRandom: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state
    }
}

enum MadeUpText {
    static let words = [
        "alpha", "bravo", "charlie", "delta", "echo", "foxtrot", "golf", "hotel", "india",
        "juliet", "kilo", "lima", "mike", "november", "oscar", "papa", "quebec", "romeo",
        "sierra", "tango", "uniform", "victor", "whiskey", "xray", "yankee", "zulu", "report",
        "meeting", "draft", "budget", "review", "notes", "plan", "update", "status", "ticket",
    ]

    static func sentence(_ random: inout SeededRandom, words count: Int) -> String {
        (0..<count).map { _ in words[Int(random.next() % UInt64(words.count))] }
            .joined(separator: " ")
    }

    static func page(characters: Int, seed: UInt64 = 7) -> String {
        var random = SeededRandom(state: seed)
        var lines: [String] = []
        var total = 0
        while total < characters {
            let line = sentence(&random, words: 3 + Int(random.next() % 12))
            lines.append(line)
            total += line.count + 1
        }
        return String(lines.joined(separator: "\n").prefix(characters))
    }
}
