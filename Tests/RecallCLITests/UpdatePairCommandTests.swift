import Foundation
import RecallKit
import Testing

@testable import RecallCLI

@Test func pairCommandsStayHiddenAndRefuseAnUnenrolledBuild() throws {
    let names = UpdateCommand.configuration.subcommands.compactMap {
        $0.configuration.commandName
    }
    #expect(names == ["run", "offer", "approve", "inspect", "propose", "stage"])
    #expect(!UpdateCommand.configuration.shouldDisplay)

    let app = ["--candidate", "/nonexistent/Candidate.app"]
    let signature = String(repeating: "A", count: 86) + "=="
    let stage = app + ["--data-dir", "/nonexistent/data", "--proposal", "/nonexistent/proposal"]
    #expect(throws: UpdatePair.Refusal.notEnrolled) {
        try UpdateCommand.Inspect.parse(app).run()
    }
    #expect(throws: UpdatePair.Refusal.notEnrolled) {
        try UpdateCommand.Propose.parse(app + ["--valid-minutes", "30"]).run()
    }
    #expect(throws: UpdatePair.Refusal.notEnrolled) {
        try UpdateCommand.Stage.parse(stage + ["--signature", signature]).run()
    }
    for minutes in ["0", "10081"] {
        #expect(throws: (any Error).self) {
            try UpdateCommand.Propose.parse(app + ["--valid-minutes", minutes])
        }
    }
    for minutes in [1, 10_080] {
        let parsed = try UpdateCommand.Propose.parse(app + ["--valid-minutes", String(minutes)])
        #expect(parsed.validMinutes == minutes)
    }
    let parsed = try UpdateCommand.Stage.parse(stage + ["--signature", signature])
    #expect(parsed.signature == Data(count: 64))
    for malformed in ["AAAA", String(signature.dropLast(2)), String(repeating: "!", count: 88)] {
        #expect(throws: (any Error).self) {
            try UpdateCommand.Stage.parse(stage + ["--signature", malformed])
        }
    }
}
