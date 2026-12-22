import Foundation
import RecallScreen

setvbuf(stdout, nil, _IOLBF, 0)
let words = Array(CommandLine.arguments.dropFirst())
let verb = words.first ?? ""
let launched = Date()

func number(_ index: Int, _ fallback: Double) -> Double {
    words.count > index ? Double(words[index]) ?? fallback : fallback
}

func scenes(_ index: Int) -> [Scene] {
    words.count > index ? [Scene(rawValue: words[index])].compactMap { $0 } : Scene.allCases
}

if ["singleshots", "realbrowser", "browse", "browsestage", "windownumbers", "evenstage", "answers", "outlive", "bursts", "crowd", "display", "idleapp", "shape", "capture", "growth", "stage", "session", "workstage"].contains(verb), ProcessInfo.processInfo.environment["PERF_CLOUD_MAC"] != "1" {
    print("This opens windows, moves the pointer or records the screen. Run it only on a cloud Mac.")
    exit(3)
}

switch verb {
case "text":
    for scene in scenes(1) {
        try TextRuns.text(
            scene, ticks: Int(number(2, 900)), gap: number(3, 30), every: Int(number(4, 1))
        )
    }
case "parts":
    for scene in scenes(1) { TextRuns.parts(scene, rounds: 60) }
case "loop":
    try TextRuns.loop(scenes(1)[0], seconds: number(2, 20))
case "day":
    try await TextRuns.day(hours: Int(number(1, 8)), engine: words.count > 2 ? words[2] : "hash")
case "video":
    try await VideoRuns.recorder(
        width: Int(number(1, 2_056)), height: Int(number(2, 1_328)), minutes: number(3, 12)
    )
case "paced":
    try await PacedVideo.run(
        width: Int(number(1, 2_056)), height: Int(number(2, 1_328)), frames: Int(number(3, 900)),
        gap: number(4, 0.03), step: number(5, 1)
    )
case "writes":
    try WriteRuns.all()
case "reload":
    try await WriteRuns.reload()
case "release":
    try await ReleaseRuns.run(Array(words.dropFirst()))
case "speech":
    try await SpeechHelper.run(words[1], hold: words[2] == "hold", files: Array(words.dropFirst(3)))
case "helper":
    try await HelperRuns.run()
case "keep":
    try await HelperRuns.keep(words[1])
case "same":
    try HelperRuns.same()
case "mixed":
    try await MixedRuns.run(seconds: Int(number(1, 90)), files: Array(words.dropFirst(2)))
case "gen":
    let place = URL(fileURLWithPath: words[1])
    try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
    try PerfHistory.generate(in: place, days: Int(number(2, 90)), perDay: Int(number(3, 1_200)), live: 400)
case "prefix":
    try PrefixRuns.run(words[1], limit: Int(number(2, 60)))
case "once":
    try OnceRuns.run(words[1], limit: Int(number(2, 60)))
case "copies":
    try TypedRuns.addCopies(words[1], count: Int(number(2, 5_000)))
case "typed":
    try TypedRuns.run(words[1], label: words[2], limits: words.dropFirst(3).compactMap(Int.init))
case "turns":
    try await WaitRuns.turns()
case "wait":
    try await WaitRuns.run()
case "hold":
    VideoRuns.hold(width: Int(number(1, 2_056)), height: Int(number(2, 1_328)))
case "stages":
    try await AudioRuns.stages(Array(words.dropFirst()))
case "offline":
    try await OfflineRuns.run(
        segments: Int(number(1, 32)), embeddings: Int(number(2, 32)),
        minutes: Int(number(3, 10)), files: Array(words.dropFirst(4))
    )
case "shipped":
    try await OfflineRuns.shipped(minutes: Int(number(1, 10)), files: Array(words.dropFirst(2)))
case "whole":
    try await AudioRuns.whole(
        Array(words.dropFirst(3)), minutes: Int(number(1, 12)), relabels: words[2] == "relabel"
    )
case "capture":
    try await CaptureRuns.run(words[1], seconds: number(2, 30), times: Int(number(3, 1)))
case "session":
    try await SessionRuns.run(
        Set(words[1].split(separator: "+").map(String.init)), work: Int(number(2, 10)),
        quiet: Int(number(3, 6)), label: words[1]
    )
case "workstage":
    WorkStage.run(work: Int(number(1, 10)), quiet: Int(number(2, 6)), hidden: Int(number(3, 100)))
case "evenstage":
    WorkStage.runEven(words[1])
case "answers":
    try await AnswerRuns.run(words[1], calls: Int(number(2, 8_000)), gap: Int(number(3, 0)))
    exit(0)
case "countcheck":
    exit(FilterCountRuns.check() ? 0 : 4)
case "browsecheck":
    exit(BrowseRuns.check() ? 0 : 4)
case "browsestage":
    BrowseStage.run(seconds: Int(number(1, 300)), go: words[2])
case "browse":
    let worked = try await BrowseRuns.run(
        label: words[1], seconds: Int(number(2, 300)), delay: number(3, 3.7),
        early: words[4] == "early", go: words[5], steady: words.contains("steady")
    )
    exit(worked ? 0 : 5)
case "singleshots":
    exit(
        try await SingleShots.run(label: words[1], bundleID: words[2], stopFile: words[3]) ? 0 : 5
    )
case "realbrowser":
    let proved = try await RealBrowserRuns.run(
        label: words[1], bundleID: words[2], delay: number(3, 3.7),
        checkedOnly: words[4] == "on", stopFile: words[5], steady: words.contains("steady")
    )
    exit(proved ? 0 : 5)
case "windownumbers":
    FilterCountRuns.numbers(Int(number(1, 70_000)), seconds: number(2, 900))
    exit(0)
case "outlive":
    try await OutliveRuns.run(seconds: Int(number(1, 300)), alone: words.contains("alone"))
    exit(0)
case "bursts":
    try await GrowthRuns.bursts(words[1], seconds: Int(number(2, 30)), rounds: Int(number(3, 2)))
case "shape":
    try await CrowdRuns.shape()
    exit(0)
case "crowd":
    try CrowdRuns.crowd(Int(number(1, 100)))
case "idleapp":
    CrowdRuns.idle()
case "display":
    CrowdRuns.display(
        width: UInt32(number(1, 1_470)), height: UInt32(number(2, 956)), doubled: words[3] == "2x"
    )
case "growth":
    try await GrowthRuns.run(words[1], batches: words.dropFirst(2).compactMap(Int.init))
case "notices":
    CaptureRuns.notices()
    exit(0)
case "stage":
    WindowStage.run(
        shown: Int(number(1, 10)), hidden: Int(number(2, 0)), changing: words[3] == "changing",
        active: words[4] == "active"
    )
case "wake":
    try await WakeRuns.run(words[1], seconds: number(2, 60))
default:
    print("unknown")
    exit(2)
}

try await Task.sleep(for: .seconds(3))
let finally = Usage.of()
var resources = rusage()
getrusage(RUSAGE_SELF, &resources)
say(
    "sum \(verb): after_MB \(f(finally.footprint)) peak_MB \(f(finally.lifetimePeak)) cpu_s \(f(finally.cpu, 2)) "
        + "wall_s \(f(Date().timeIntervalSince(launched))) faults \(resources.ru_minflt) "
        + "system_s \(f(Double(resources.ru_stime.tv_sec) + Double(resources.ru_stime.tv_usec) / 1e6, 2))"
)
