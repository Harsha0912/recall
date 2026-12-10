// Target: new test target RecallCLITests, dependencies: ["RecallCLI"]
// (Package.swift: .testTarget(name: "RecallCLITests", dependencies: ["RecallCLI"]))
import ArgumentParser
@testable import RecallCLI
import Testing

struct InterrogateSearchLimitTests {
    /// SQLite treats a negative LIMIT as "no limit", and 0 prints "No matches."
    @Test(arguments: ["--limit=-1", "--limit=0"])
    func nonPositiveLimitIsRejected(_ flag: String) {
        #expect(throws: (any Error).self) {
            _ = try SearchCommand.parse(["budget", flag])
        }
    }
}
