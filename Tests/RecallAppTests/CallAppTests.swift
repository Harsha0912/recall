import AppKit
import Testing

@testable import RecallApp

struct CallAppTests {
    private static func process(
        path: String = "/Applications/Call.app/Contents/MacOS/Call",
        started: Double = 100
    ) -> ZoomCall.Program {
        ZoomCall.Program(pid: 42, path: path, user: 501, started: started)
    }

    private struct Result: Equatable {
        var app: String?
        var questions = 0
        var waits = 0
        var log: [String] = []
    }

    private func find(
        _ answers: [String?],
        processes: [ZoomCall.Program?] = [process()]
    ) -> Result {
        var result = Result()
        var looks = 0
        result.app = CallApp.find(
            42,
            ask: { _ in
                defer { result.questions += 1 }
                return answers[min(result.questions, answers.count - 1)]
            },
            process: { _ in
                defer { looks += 1 }
                return processes[min(looks, processes.count - 1)]
            },
            wait: { result.waits += 1 },
            log: { result.log.append($0) }
        )
        return result
    }

    private let again = "macOS had no answer for a moment, asked again"

    @Test func anAnswerIsTakenAtOnce() {
        #expect(find(["call"]) == Result(app: "call", questions: 1))
    }

    @Test(arguments: 1...5)
    func aMissingAnswerIsAskedAgainWhileTheProcessIsThere(missing: Int) {
        let answers = Array(repeating: nil, count: missing) + ["call"]
        #expect(
            find(answers)
                == Result(app: "call", questions: missing + 1, waits: missing, log: [again])
        )
    }

    @Test func fiveMoreMissingAnswersAreEnough() {
        #expect(find([nil]) == Result(questions: 6, waits: 5, log: ["macOS has no answer"]))
    }

    @Test func aProgramThatQuitIsNotAskedForAgain() {
        #expect(
            find([nil, "call"], processes: [nil])
                == Result(questions: 1, log: ["its process is gone or changed"])
        )
        #expect(
            find([nil, "call"], processes: [Self.process(), nil])
                == Result(questions: 2, waits: 1, log: ["its process is gone or changed"])
        )
    }

    @Test func aProcessIDThatNowBelongsToAnotherProgramIsNotTrusted() {
        for other in [Self.process(started: 101), Self.process(path: "/bin/ls")] {
            let result = find([nil, "call"], processes: [Self.process(), other])
            #expect(
                result
                    == Result(questions: 2, waits: 1, log: ["its process is gone or changed"])
            )
        }
    }

    private final class App: NSRunningApplication {
        let id: String
        let quit: Bool

        init(_ id: String, quit: Bool = false) {
            self.id = id
            self.quit = quit
            super.init()
        }

        override var bundleIdentifier: String? { id }
        override var isTerminated: Bool { quit }
    }

    private func isInCall(_ answers: [App?]) -> Bool {
        let user = MeetingSignalHardware.SoundUser(
            pid: getppid(),
            bundle: "com.microsoft.teams2",
            input: true,
            output: true
        )
        var questions = 0
        let activity = MeetingSignalHardware.activity(
            of: [user],
            meet: false,
            runs: { pid, bundle in
                MeetingSignalHardware.runs(pid, as: bundle) { _ in
                    defer { questions += 1 }
                    return answers[min(questions, answers.count - 1)]
                }
            }
        )
        return activity?.processes.count == 1
    }

    @Test func aCallGoesOnAfterAMissingAnswerButNotWithAnotherOrAQuitApp() {
        let teams = App("com.microsoft.teams2")
        #expect(isInCall([teams]))
        #expect(isInCall([nil, teams]))
        #expect(!isInCall([nil]))
        #expect(!isInCall([nil, App("com.example.other")]))
        #expect(!isInCall([nil, App("com.microsoft.teams2", quit: true)]))
        #expect(!isInCall([App("com.microsoft.teams2", quit: true), teams]))
    }

    @Test func theRealAnswerForThisProgramAndForNone() {
        let own = ProcessInfo.processInfo.processIdentifier
        #expect(ZoomCall.program(own) != nil)
        #expect(CallApp.running(-1) == nil)
    }
}
