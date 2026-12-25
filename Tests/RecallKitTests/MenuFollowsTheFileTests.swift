import Foundation
import RecallCore
import Testing
import os

@testable import RecallKit

private actor Recorder: CaptureSource {
    nonisolated let name = "Audio"
    private(set) var isPaused: Bool?

    func start() async throws {}
    func stop() async {}
    func apply(_ state: RecordingState) async { isPaused = state.paused }
    func statusLine() async -> String { "fine" }
    func discardBuffered() async {}
}

private final class Menu: Sendable {
    private let shown: OSAllocatedUnfairLock<RecordingState>
    private let control: RecordingControl
    private let watcher = OSAllocatedUnfairLock<RecordingObservation?>(initialState: nil)
    private let deliveries = OSAllocatedUnfairLock(initialState: 0)

    init(_ control: RecordingControl) {
        self.control = control
        shown = OSAllocatedUnfairLock(initialState: control.currentOrPaused())
    }

    var saysPaused: Bool { shown.withLock { $0.paused } }

    var shows: RecordingState { shown.withLock { $0 } }

    var timesTold: Int { deliveries.withLock { $0 } }

    func watch() -> RecordingObservation {
        let watching = control.observe { [weak self] state in
            self?.deliveries.withLock { $0 += 1 }
            self?.show(state)
        }
        watcher.withLock { $0 = watching }
        return watching
    }

    private func show(_ state: RecordingState) {
        watcher.withLock { $0 }?.recheckIfDifferent(from: state)
        shown.withLock { $0 = state }
    }

    func click(paused: Bool) throws {
        do {
            show(try control.update { $0.paused = paused })
        } catch let error as RecordingControlError where error.isPausedAnyway {
            show(control.currentOrPaused())
            throw error
        }
    }
}

private func unlessOvertaken(_ change: () throws -> Void) throws {
    do {
        try change()
    } catch let error as RecordingControlError where error.isUnsavedChange {}
}

@Suite(.timeLimit(.minutes(5))) struct MenuFollowsTheFileTests {
    @Test(arguments: [true, false])
    func theMenuNoticesThatAnotherWayUndidItsClick(clicksPause: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-menu-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let control = RecordingControl(dataDirectory: folder)
        try control.write(RecordingState(paused: !clicksPause))
        let recorder = Recorder()
        let live = LiveSources(sources: [recorder])
        await live.start(control: control)
        let menu = Menu(control)
        let watching = menu.watch()
        defer { watching.cancel() }

        try menu.click(paused: clicksPause)
        _ = try control.update { $0.paused = !clicksPause }

        try await waitFor { menu.saysPaused != clicksPause }
        #expect(control.currentOrPaused().paused != clicksPause)

        _ = try control.update { $0.paused = clicksPause }
        try await waitFor { await recorder.isPaused == clicksPause }
        try await waitFor { menu.saysPaused == clicksPause }
        await live.stop()
    }

    @Test func manyQuickChangesFromBothSidesSettleOnTheFile() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-menu-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let control = RecordingControl(dataDirectory: folder)
        try control.write(RecordingState())
        let menu = Menu(control)
        let watching = menu.watch()
        defer { watching.cancel() }

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for step in 0..<60 {
                    try unlessOvertaken { try menu.click(paused: step.isMultiple(of: 2)) }
                    try await Task.sleep(for: .milliseconds(20))
                }
            }
            group.addTask {
                for step in 0..<90 {
                    try unlessOvertaken {
                        _ = try control.update {
                            $0.paused = step.isMultiple(of: 3)
                            $0.callMode = step.isMultiple(of: 2)
                        }
                    }
                    try await Task.sleep(for: .milliseconds(13))
                }
            }
            try await group.waitForAll()
        }

        try await waitFor { menu.shows == control.currentOrPaused() }
        let told = menu.timesTold
        try await Task.sleep(for: .seconds(3))
        #expect(menu.timesTold - told <= 2)
        #expect(menu.shows == control.currentOrPaused())
    }
}

@Test func theAppGivesTheMenuItsWatcher() throws {
    let file = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/RecallApp/AppDelegate.swift")
    let text = try String(contentsOf: file, encoding: .utf8)
    let parts = text.components(separatedBy: "private func watchControlFile() {\n")
    try #require(parts.count == 2)
    let body = try #require(parts[1].components(separatedBy: "\n    }\n").first)
    let lines = body.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    #expect(lines.contains("let observation = controller.control.observe { [weak self] state in"))
    #expect(lines.contains("controlObservation = observation"))
    #expect(lines.contains("controller.follow(observation)"))
}
