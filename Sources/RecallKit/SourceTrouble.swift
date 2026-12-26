import Foundation

public struct SourceTrouble: OptionSet, Equatable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let screenText = SourceTrouble(rawValue: 1)
    public static let video = SourceTrouble(rawValue: 2)
    public static let microphone = SourceTrouble(rawValue: 4)
    public static let systemAudio = SourceTrouble(rawValue: 8)

    static let sources: Set<String> = ["Screen text", "Visual record", "Audio"]

    private static let notStarted = ["failed to start", "stop still running", "not answering"]
    private static let audioProblems = [
        "waiting to retry", "needs ", "saving nothing", "not answering",
    ]

    public init(lines: [String]) {
        self = []
        for line in lines {
            if Self.line(line, of: "Screen text", hasAny: Self.notStarted + ["error:", "needs "]) {
                insert(.screenText)
            }
            if Self.line(
                line,
                of: "Visual record",
                hasAny: Self.notStarted + ["stopped (", "needs "]
            ) {
                insert(.video)
            }
            if Self.line(line, of: "Audio", hasAny: Self.notStarted) {
                formUnion([.microphone, .systemAudio])
            }
            if Self.line(
                line,
                of: "Audio",
                hasAny: (Self.audioProblems + ["not connected"]).map { "mic " + $0 }
            ) {
                insert(.microphone)
            }
            if Self.line(line, of: "Audio", hasAny: Self.audioProblems.map { "system " + $0 })
                || line.hasPrefix("Audio: ")
                    && Self.audioProblems.contains(where: { line.contains(", system " + $0) })
            {
                insert(.systemAudio)
            }
        }
    }

    private static func line(_ line: String, of source: String, hasAny starts: [String]) -> Bool {
        starts.contains { line.hasPrefix("\(source): \($0)") }
    }
}
