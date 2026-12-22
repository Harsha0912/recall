import Testing

@testable import RecallCore

@Test func findsCompilerErrorsWithTheHomeFolderShortened() {
    let xcode = """
        /Users/sam/recall/Sources/App.swift:12:5: error: cannot find 'foo' in scope
        /Users/sam/recall/Sources/App.swift:14:9: warning: variable 'x' was never used
        """

    #expect(
        ErrorLineDetector.errors(in: xcode) == [
            "~/recall/Sources/App.swift:12:5: error: cannot find 'foo' in scope"
        ]
    )
}

@Test func findsSwiftCrashesAndTheLastLineOfAPythonTraceback() {
    let crash = "Thread 1: Fatal error: Unexpectedly found nil while unwrapping an Optional value"
    let python = """
        Traceback (most recent call last):
          File "/Users/sam/tools/count.py", line 3, in <module>
            total = int(sys.argv[1])
        ValueError: invalid literal for int() with base 10: 'x'
        """

    #expect(ErrorLineDetector.errors(in: crash) == [crash])
    #expect(
        ErrorLineDetector.errors(in: python) == [
            "ValueError: invalid literal for int() with base 10: 'x'"
        ]
    )
}

@Test func findsNpmAndNodeErrorsOnce() {
    let npm = """
        npm ERR! code ENOENT
        npm error code ERESOLVE
        Error: Cannot find module 'express'
        Error: Cannot find module 'express'
        """

    #expect(
        ErrorLineDetector.errors(in: npm) == [
            "npm ERR! code ENOENT",
            "npm error code ERESOLVE",
            "Error: Cannot find module 'express'",
        ]
    )
}

@Test func findsBrowserConsoleErrors() {
    let console = """
        Uncaught TypeError: Cannot read properties of undefined (reading 'map')
        Uncaught (in promise) Error: Request failed with status code 401
        """

    #expect(ErrorLineDetector.errors(in: console).count == 2)
}

@Test func findsHTTPErrorsInPageTitles() {
    #expect(ErrorLineDetector.errors(in: "", title: "404 Not Found") == ["404 Not Found"])
    #expect(ErrorLineDetector.errors(in: "", title: "502 Bad Gateway · nginx").count == 1)
    #expect(ErrorLineDetector.errors(in: "", title: "Room 404 is down the hall").isEmpty)
    #expect(ErrorLineDetector.errors(in: "404 Not Found: the page does not exist").isEmpty)
}

@Test func ignoresOrdinaryTextAboutErrors() {
    let text = """
        No errors found
        Error handling in Swift
        Build Succeeded, errors: 0
        HTTP/1.1 200 OK
        """

    #expect(ErrorLineDetector.errors(in: text).isEmpty)
}

@Test func theQuickCheckAgreesWithTheFullSearchForMarkers() {
    let pieces = [
        "rror: ", "Exception: ", "npm ERR!", "npm error", "rror:", " ", "E", "e", "\u{301}",
        "\u{200D}", "\u{FE0F}", "\u{AD}", "\u{212A}", "é", "\n", "\r\n", "👩‍💻", "npm ", "ERR!", "x",
    ]
    var state: UInt64 = 11
    func pick() -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int(state >> 33) % pieces.count
    }
    var matches = 0
    for _ in 0..<20_000 {
        let text = (0..<6).map { _ in pieces[pick()] }.joined()
        let expected = ErrorLineDetector.markers.contains { text.contains($0) }
        matches += expected ? 1 : 0
        #expect(ErrorLineDetector.mightHaveError(text) == expected)
    }
    #expect(matches > 1_000)
    #expect(!ErrorLineDetector.mightHaveError(""))
}
