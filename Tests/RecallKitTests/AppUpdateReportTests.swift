import Foundation
import Testing

@testable import RecallKit

private let written = Date(timeIntervalSince1970: 1_800_000_000)

private func status() -> AppStatus {
    AppStatus(
        pid: 4242,
        version: "1.0.0",
        accessibilityTrusted: true,
        state: .paused,
        writtenAt: written
    )
}

private func folder() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-update-report-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Test func theUpdateReportRoundTripsThroughTheStatusFileToTheSecond() throws {
    let directory = try folder()
    defer { try? FileManager.default.removeItem(at: directory) }
    var sent = status()
    sent.appUpdate = AppUpdateReport(
        phase: .restarting,
        line: "Recall restarts in a few seconds to install 2.1.",
        version: "2.1",
        session: UUID(),
        cancelable: true,
        requests: AppUpdateReport.requestsVersion,
        answers: [
            AppUpdateReport.Answer(
                request: UUID(),
                outcome: .checked,
                at: written.addingTimeInterval(-3),
                session: UUID(),
                running: true,
                readiness: AppUpdateReport.Readiness(
                    signed: true,
                    schema: 10,
                    history: true,
                    historyBefore: written.addingTimeInterval(-4)
                )
            )
        ]
    )

    try AppStatusFile.write(sent, in: directory)
    let read = try #require(try AppStatusFile.read(in: directory))

    #expect(read.appUpdate == sent.appUpdate)
    #expect(read.appUpdate?.isRunning == true)
}

@Test func statusFromAnOlderBuildHasNoUpdateReport() throws {
    let directory = try folder()
    defer { try? FileManager.default.removeItem(at: directory) }
    try AppStatusFile.write(status(), in: directory)
    let url = AppStatusFile.url(in: directory)
    var object = try #require(
        try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
    )
    #expect(object["appUpdate"] == nil)
    object["futureField"] = ["anything": 1]
    try JSONSerialization.data(withJSONObject: object).write(to: url)

    let read = try #require(try AppStatusFile.read(in: directory))
    #expect(read.appUpdate == nil)
    #expect(read.state == .paused)
}

@Test func aNewerOrDamagedReportStillLetsTheStatusRead() throws {
    let directory = try folder()
    defer { try? FileManager.default.removeItem(at: directory) }
    try AppStatusFile.write(status(), in: directory)
    let url = AppStatusFile.url(in: directory)
    var object = try #require(
        try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
    )
    object["appUpdate"] = [
        "phase": "teleporting", "line": 7, "answers": "yesterday", "requests": "many",
    ]
    try JSONSerialization.data(withJSONObject: object).write(to: url)

    let read = try #require(try AppStatusFile.read(in: directory))
    #expect(read.appUpdate == AppUpdateReport(phase: .unknown, line: ""))
    #expect(read.appUpdate?.isRunning == false)
}

@Test func onlyACompleteDeveloperIDSignedCopyQualifies() throws {
    try staged { app in
        let inspect = { (url: URL) in try UpdateIdentity(check: signed).inspect(bundle: url) }
        #expect(
            SignedUpdateIdentity.check(
                bundle: app.root,
                inspect: inspect,
                developerID: { _ in true }
            )
                == .eligible(team: "TEST")
        )
        #expect(
            SignedUpdateIdentity.check(
                bundle: app.root,
                inspect: inspect,
                developerID: { _ in false }
            ) == .notDeveloperID
        )
        #expect(SignedUpdateIdentity.check(bundle: app.root) == .unverified)
        #expect(!SignedUpdateIdentity.satisfiesDeveloperID(app.root))

        var unstamped = app
        unstamped.info.removeValue(forKey: "RecallRevision")
        try unstamped.save()
        #expect(
            SignedUpdateIdentity.check(
                bundle: app.root,
                inspect: inspect,
                developerID: { _ in true }
            )
                == .unverified
        )
    }
}
