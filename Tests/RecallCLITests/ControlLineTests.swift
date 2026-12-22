import Foundation
import RecallKit
import Testing

@testable import RecallCLI

private let accessibility = "screen text (needs Accessibility)"

private struct Folder {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-control-line-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: url) }

    func write(
        _ state: AppStatus.State,
        accessibility: Bool = true,
        screen: PermissionState? = .granted,
        microphone: PermissionState? = .granted,
        message: String? = nil,
        pid: Int32 = ProcessInfo.processInfo.processIdentifier,
        at date: Date = Date()
    ) throws {
        try AppStatusFile.write(
            AppStatus(
                pid: pid,
                version: "0.1.0",
                accessibilityTrusted: accessibility,
                state: state,
                message: message,
                writtenAt: date,
                screenRecording: screen,
                microphone: microphone
            ),
            in: url
        )
    }

    func recall(_ arguments: String...) throws -> [String] {
        let process = Process()
        process.executableURL = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("recall")
        process.arguments = arguments + ["--data-dir", url.path]
        process.environment = ["HOME": url.path, "PATH": "/usr/bin:/bin"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
    }

    func switches() throws -> String {
        let lines = try recall("status")
        let start = try #require(lines.firstIndex { $0.hasPrefix("Switches:") })
        return lines[start...(start + 1)].joined(separator: "\n")
    }
}

private final class Marker {}

private func deadPID() throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try process.run()
    process.waitUntilExit()
    return process.processIdentifier
}

@Test func resumeDoesNotSayRecordingWhenRecallNeverRan() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let lines = try folder.recall("resume")
    #expect(lines.first == "not paused, call mode off, visual record on")
    #expect(lines[1].contains("has not run") && lines[1].contains("Open Recall"))
    let switches = try folder.switches()
    #expect(switches.hasPrefix("Switches:      not paused,"))
    #expect(switches.contains("\n  Recall.app has not run"))
}

@Test func resumeDoesNotSayRecordingAfterRecallQuit() throws {
    let folder = try Folder()
    defer { folder.remove() }
    try folder.write(.recording, pid: deadPID())
    let lines = try folder.recall("resume")
    #expect(lines.first == "not paused, call mode off, visual record on")
    #expect(lines[1] == "Recall.app is not running, so it is not recording. Open Recall to start.")
    #expect(try folder.switches().contains("\n  Recall.app is not running"))
}

@Test(arguments: [AppStatus.State.needsPermission, .paused])
func resumeNamesAMissingAccessibilityPermission(state: AppStatus.State) throws {
    let folder = try Folder()
    defer { folder.remove() }
    try folder.write(state, accessibility: false)
    let text = try folder.recall("resume").joined(separator: "\n")
    #expect(text.hasPrefix("not paused,"))
    #expect(text.contains("Not being saved: \(accessibility)."))
    #expect(text.contains("Run `recall permissions`"))
    #expect(!text.contains("microphone"))
}

@Test func statusNamesAMissingAccessibilityPermissionByTheSwitches() throws {
    let folder = try Folder()
    defer { folder.remove() }
    try folder.write(.needsPermission, accessibility: false)
    let switches = try folder.switches()
    #expect(switches.hasPrefix("Switches:      not paused,"))
    #expect(switches.contains(accessibility))
}

@Test func resumeSaysRecordingOnlyWhenRecallReportsIt() throws {
    let folder = try Folder()
    defer { folder.remove() }
    try folder.write(.recording)
    #expect(
        try folder.recall("resume") == ["recording, call mode off, visual record on", ""]
    )
}

@Test func aRecallThatWentQuietIsNotCalledRecording() throws {
    let folder = try Folder()
    defer { folder.remove() }
    try folder.write(.recording, message: "Made up quiet notice")
    let switches = try folder.switches()
    #expect(switches.hasPrefix("Switches:      not paused,"))
    #expect(switches.contains("may be missing some of what it should record"))
    #expect(!switches.contains("Made up"), "the line above already says it")
    #expect(try folder.recall("pause") == ["paused, call mode off, visual record on", ""])
    #expect(!(try folder.switches().contains("may be missing")))
}

@Test func recordingStillNamesWhatOtherMissingPermissionsLeaveOut() throws {
    let folder = try Folder()
    defer { folder.remove() }
    try folder.write(.recording, screen: .denied, microphone: .notAsked)
    let text = try folder.recall("resume").joined(separator: "\n")
    #expect(text.hasPrefix("recording,"))
    #expect(text.contains("screen video (needs Screen Recording), microphone (needs Microphone)."))
}

@Test func screenVideoTurnedOffIsNotReportedAsBlocked() throws {
    let folder = try Folder()
    defer { folder.remove() }
    try folder.write(.recording, screen: .denied)
    try Data(#"{"visualRecord":{"enabled":false}}"#.utf8)
        .write(to: folder.url.appendingPathComponent("config.json"))
    #expect(!(try folder.recall("resume").joined().contains("screen video")))
}

@Test func aQuietRunningRecallIsNotCalledRecordingOrStopped() throws {
    let folder = try Folder()
    defer { folder.remove() }
    try folder.write(.recording, at: Date().addingTimeInterval(-3_600))
    let text = try folder.recall("resume").joined(separator: "\n")
    #expect(text.hasPrefix("not paused,"))
    #expect(text.contains("may not be recording"))
}

@Test func aProblemStaysVisibleAfterRecallGoesQuiet() throws {
    let folder = try Folder()
    defer { folder.remove() }
    try folder.write(.error, at: Date().addingTimeInterval(-3_600))
    let lines = try folder.recall("status")
    let start = try #require(lines.firstIndex { $0.hasPrefix("Switches:") })
    #expect(lines[start + 1].contains("last reported a problem"))
    #expect(lines[start + 1].contains("before you quit or reopen Recall"))
    #expect(lines.contains { $0.hasPrefix("Recall app:    not reporting (last seen") })
}

@Test func aProblemBeforeRecallStoppedIsNotAnsweredWithJustOpenRecall() throws {
    let folder = try Folder()
    defer { folder.remove() }
    try folder.write(.error, pid: deadPID())
    let text = try folder.recall("resume").joined(separator: "\n")
    #expect(text.contains("is not running"))
    #expect(text.contains("Check that the data folder is complete, then open Recall."))
}

@Test(
    arguments: [
        (.needsPermission, .granted, true), (.needsPermission, .denied, false),
        (.paused, .granted, false), (.starting, .granted, false), (.error, .granted, true),
    ] as [(AppStatus.State, PermissionState, Bool)]
)
func otherRecordingIsMentionedOnlyWhenSomethingCanStillRecord(
    state: AppStatus.State,
    others: PermissionState,
    expected: Bool
) throws {
    let folder = try Folder()
    defer { folder.remove() }
    try folder.write(state, accessibility: false, screen: others, microphone: others)
    let text = try folder.recall("resume").joined()
    #expect(text.contains("Not being saved: \(accessibility)"))
    #expect(text.contains("Other recording may continue.") == expected)
}

@Test(
    arguments: [
        (.paused, nil, "is starting to record"), (.starting, nil, "is starting to record"),
        (.paused, "screen locked", "is waiting (screen locked)"),
        (.error, "disk full", "reported a problem"),
    ] as [(AppStatus.State, String?, String)]
)
func resumeSaysWhatARunningRecallIsWaitingFor(
    state: AppStatus.State,
    message: String?,
    expected: String
) throws {
    let folder = try Folder()
    defer { folder.remove() }
    try folder.write(state, message: message)
    let text = try folder.recall("resume").joined(separator: "\n")
    #expect(text.hasPrefix("not paused,"))
    #expect(text.contains(expected))
}

@Test func anUnreadableAppStatusIsNotCalledRecording() throws {
    let folder = try Folder()
    defer { folder.remove() }
    try Data("{".utf8).write(to: AppStatusFile.url(in: folder.url))
    let text = try folder.recall("resume").joined(separator: "\n")
    #expect(text.hasPrefix("not paused,"))
    #expect(text.contains("Cannot tell"))
}

@Test func pauseStaysOneLineWhateverRecallIsDoing() throws {
    let folder = try Folder()
    defer { folder.remove() }
    #expect(try folder.recall("pause") == ["paused, call mode off, visual record on", ""])
}
