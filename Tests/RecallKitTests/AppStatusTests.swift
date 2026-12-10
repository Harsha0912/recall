import Foundation
import RecallKit
import Testing

private let sample = AppStatus(
    pid: 4242,
    version: "0.1.0",
    accessibilityTrusted: true,
    state: .recording,
    lastCaptureAt: Date(timeIntervalSince1970: 1_000),
    writtenAt: Date(timeIntervalSince1970: 1_010)
)

@Test func appStatusFileRoundTripsAndIsPrivate() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-status-tests-\(UUID().uuidString)")

    try AppStatusFile.write(sample, in: folder)

    #expect(try AppStatusFile.read(in: folder) == sample)
    let path = AppStatusFile.url(in: folder).path
    let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]
    #expect((mode as? NSNumber)?.intValue == 0o600)
    let json = try String(contentsOfFile: path, encoding: .utf8)
    #expect(json.contains("\"state\" : \"recording\""))
}

@Test func missingAppStatusFileReadsAsNil() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    #expect(try AppStatusFile.read(in: folder) == nil)
}

@Test func appStatusIsStaleWhenTheProcessIsGoneOrSilent() {
    let soon = Date(timeIntervalSince1970: 1_020)
    #expect(!sample.isStale(now: soon, isRunning: { _ in true }))
    #expect(sample.isStale(now: soon, isRunning: { _ in false }))
    let muchLater = Date(timeIntervalSince1970: 1_010 + 5 * AppStatus.heartbeat)
    #expect(sample.isStale(now: muchLater, isRunning: { _ in true }))
}

@Test func thisProcessCountsAsRunning() {
    #expect(AppStatus.processIsRunning(ProcessInfo.processInfo.processIdentifier))
}

@Test func milestoneOneStatusFilesStillLoad() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-status-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let oldFile = """
        {"accessibilityTrusted": true, "pid": 1, "state": "recording",
         "version": "0.1.0", "writtenAt": "2026-11-28T10:00:00Z"}
        """
    try Data(oldFile.utf8).write(to: AppStatusFile.url(in: folder))

    let status = try #require(try AppStatusFile.read(in: folder))

    #expect(status.screenRecording == nil)
    #expect(status.microphone == nil)
    #expect(status.sources == nil)
}

@Test func permissionReportListsWhatIsMissing() {
    let report = PermissionReport(
        accessibility: .granted,
        screenRecording: .denied,
        microphone: .notAsked
    )

    #expect(report.missing == [.screenRecording, .microphone])
    #expect(
        Permission.microphone.settingsURL?.absoluteString.hasSuffix("Privacy_Microphone") == true
    )
}
