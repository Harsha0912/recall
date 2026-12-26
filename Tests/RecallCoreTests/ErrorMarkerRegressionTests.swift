import Testing

@testable import RecallCore

@Test func aLineThatOnlyNamesAnExceptionIsStillAnError() {
    let line = "java.lang.IllegalStateException: name is missing"

    #expect(ErrorLineDetector.errors(in: "started\n\(line)\ndone") == [line])
}
