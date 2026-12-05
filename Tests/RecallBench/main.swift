import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

let arguments = CommandLine.arguments
let scratch = URL(
    fileURLWithPath: ProcessInfo.processInfo.environment["RECALL_BENCH_DIR"]
        ?? NSTemporaryDirectory()
)
let history = Int(ProcessInfo.processInfo.environment["RECALL_BENCH_MOMENTS"] ?? "") ?? 20_000
let audioHistory = Int(ProcessInfo.processInfo.environment["RECALL_BENCH_AUDIO"] ?? "") ?? 20_000
let only = Set(arguments.dropFirst())

func wanted(_ name: String) -> Bool {
    only.isEmpty || only.contains(name)
}

if wanted("screen") {
    ScreenTextBench.run(interval: 2)
}
if only.contains("ax") {
    AccessibilityBench.run()
}
if wanted("db") {
    try DatabaseBench.run(
        scratch: scratch,
        interval: 2,
        history: history,
        audioHistory: audioHistory
    )
}
if wanted("audio") {
    try AudioBench.run()
}
if only.contains("speech") {
    try await SpeechBench.run()
}
if only.contains("ocr") {
    try OCRBench.run(spec: ProcessInfo.processInfo.environment["RECALL_BENCH_OCR"] ?? "")
}
if wanted("video") {
    try await VideoBench.run(scratch: scratch, fps: 1)
}
