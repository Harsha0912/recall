import Foundation
import Testing

@testable import RecallServer

@Test func thePageFilesAreFoundInTheTestBundle() throws {
    let folder = try #require(SearchPageFiles.folder, "Recall_RecallServer.bundle is missing")
    let names = SearchPageFiles.allNames(in: folder)

    for name in [
        "index.html", "style.css", "app.js", "api.js", "dom.js", "filters.js", "results.js",
        "scrubber.js", "transcript.js",
    ] {
        #expect(names.contains(name), "missing \(name)")
    }
}

let bundleLayouts = [
    SearchPageFiles.folderName, "Contents/Resources/\(SearchPageFiles.folderName)",
]

@Test(arguments: bundleLayouts)
func theCLIInsideRecallAppFindsTheBundleInResources(inside: String) throws {
    let app = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-bundle-test-\(UUID().uuidString)/Recall.app")
    defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
    let page = app.appendingPathComponent(
        "Contents/Resources/\(SearchPageFiles.bundleName)/\(inside)"
    )
    try FileManager.default.createDirectory(at: page, withIntermediateDirectories: true)
    let binary = app.appendingPathComponent("Contents/MacOS/recall")

    let found = SearchPageFiles.findFolder(near: SearchPageFiles.searchPlaces(binary: binary))

    #expect(found?.standardizedFileURL == page.standardizedFileURL)
}

private func runSearchPageDir(_ bundle: URL) throws -> (status: Int32, output: String) {
    let script = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("scripts/search-page-dir.sh")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    process.arguments = [script.path, bundle.path]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = Pipe()
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let output = String(decoding: data, as: UTF8.self)
    return (process.terminationStatus, output.trimmingCharacters(in: .whitespacesAndNewlines))
}

@Test(arguments: bundleLayouts)
func theBuildScriptFindsThePageInEitherBundleLayout(inside: String) throws {
    let bundle = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-bundle-test-\(UUID().uuidString)")
        .appendingPathComponent(SearchPageFiles.bundleName)
    defer { try? FileManager.default.removeItem(at: bundle.deletingLastPathComponent()) }
    let page = bundle.appendingPathComponent(inside)
    try FileManager.default.createDirectory(at: page, withIntermediateDirectories: true)
    try Data("<html>".utf8).write(to: page.appendingPathComponent("index.html"))

    let result = try runSearchPageDir(bundle)

    #expect(result.status == 0)
    #expect(result.output == page.path)
}

@Test func theBuildScriptFailsWhenTheBundleHasNoPage() throws {
    let bundle = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-bundle-test-\(UUID().uuidString)")
        .appendingPathComponent(SearchPageFiles.bundleName)
    defer { try? FileManager.default.removeItem(at: bundle.deletingLastPathComponent()) }
    try FileManager.default.createDirectory(
        at: bundle.appendingPathComponent("Contents/Resources"),
        withIntermediateDirectories: true
    )

    let result = try runSearchPageDir(bundle)

    #expect(result.status == 1)
    #expect(result.output.isEmpty)
}

@Test func everyFileThePageLoadsExists() throws {
    let folder = try #require(SearchPageFiles.folder)
    let names = Set(SearchPageFiles.allNames(in: folder))
    var wanted: [String] = []
    for name in names {
        let text = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
        for match in text.matches(of: /(?:src|href)="([a-z0-9-]+\.(?:js|css))"/) {
            wanted.append(String(match.1))
        }
        for match in text.matches(of: /from "\.\/([a-z0-9-]+\.js)"/) {
            wanted.append(String(match.1))
        }
    }
    #expect(!wanted.isEmpty)
    for name in wanted {
        #expect(names.contains(name), "\(name) is loaded but not in the bundle")
    }
}

@Test func thePageNeverTurnsDataIntoMarkupOrCode() throws {
    let folder = try #require(SearchPageFiles.folder)
    let banned = [
        "innerHTML", "outerHTML", "insertAdjacentHTML", "document.write", "eval(",
        "new Function", "createContextualFragment", "DOMParser", "srcdoc",
    ]
    for name in SearchPageFiles.allNames(in: folder) {
        let text = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
        for word in banned {
            #expect(!text.contains(word), "\(name) uses \(word)")
        }
        #expect(!text.contains("://"), "\(name) refers to another site")
    }
    let html = try String(
        contentsOf: folder.appendingPathComponent("index.html"),
        encoding: .utf8
    )
    #expect(html.firstMatch(of: /<script(?![^>]*\bsrc=)/) == nil, "inline <script>")
    #expect(html.firstMatch(of: /\son[a-z]+=/) == nil, "inline event handler")
    #expect(html.firstMatch(of: /\sstyle=/) == nil, "inline style")
}

@Test func thePageIsServedWithoutATokenAndWithStrictHeaders() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let page = try await test.fetch("/ui/")
    let script = try await test.fetch("/ui/app.js")
    let style = try await test.fetch("/ui/style.css")

    #expect(page.status == 200)
    #expect(page.headers["content-type"] == "text/html; charset=utf-8")
    #expect(String(decoding: page.body, as: UTF8.self).contains("<title>Recall search</title>"))
    #expect(script.status == 200)
    #expect(script.headers["content-type"] == "text/javascript; charset=utf-8")
    #expect(style.headers["content-type"] == "text/css; charset=utf-8")
    for headers in [page.headers, script.headers, style.headers] {
        expectSecurityHeaders(headers)
    }
}

@Test func dataAnswersCarryTheSameHeadersEvenWhenRefused() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let search = try await test.fetch("/v1/search?q=budget", token: test.token)
    let refused = try await test.fetch("/v1/search?q=budget")

    #expect(search.status == 200)
    #expect(refused.status == 401)
    expectSecurityHeaders(search.headers)
    expectSecurityHeaders(refused.headers)
}

func expectSecurityHeaders(_ headers: [String: String]) {
    #expect(
        headers["content-security-policy"]
            == "default-src 'none'; script-src 'self'; style-src 'self'; img-src blob: 'self'; "
            + "connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
    )
    #expect(headers["x-content-type-options"] == "nosniff")
    #expect(headers["referrer-policy"] == "no-referrer")
    #expect(headers["cache-control"] == "no-store")
    #expect(headers["cross-origin-resource-policy"] == "same-origin")
}

@Test(arguments: ["/", "/ui"])
func theRootAndBareUIPathLeadToThePage(path: String) async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let response = try await test.fetch(path)

    #expect(response.status == 308)
    #expect(response.headers["location"] == "/ui/")
}

@Test func onlyThePageFilesCanBeFetched() async throws {
    let paths = [
        "/ui/missing.js", "/ui/../server-token", "/ui/%2e%2e/server-token", "/ui/sub/app.js",
        "/ui/app.swift", "/ui/.hidden.js",
    ]
    let test = try await TestServer.start()
    defer { test.stop() }

    for path in paths {
        let response = try await RawHTTP.send(
            "GET \(path) HTTP/1.1\r\nHost: 127.0.0.1:\(test.port)\r\n\r\n",
            port: test.port
        )

        #expect(
            response.hasPrefix("HTTP/1.1 404") || response.hasPrefix("HTTP/1.1 400"),
            "\(path)"
        )
        #expect(!response.contains(test.token), "\(path)")
    }
}

@Test func thePageFilesHoldNoCapturedText() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    for name in SearchPageFiles.allNames() {
        let file = try await test.fetch("/ui/\(name)")
        let text = String(decoding: file.body, as: UTF8.self)
        #expect(!text.contains("quarterly budget"), "\(name) holds captured text")
    }
}

@Test func theBrowsersIconRequestGetsAnEmptyAnswer() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }

    let response = try await test.fetch("/favicon.ico")

    #expect(response.status == 204)
    #expect(response.body.isEmpty)
}
