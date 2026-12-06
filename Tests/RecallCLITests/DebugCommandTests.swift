import Foundation
import RecallKit
import Testing

@testable import RecallCLI

@Test func simulatingWithoutTestHooksIsRefusedWithAClearMessage() {
    let folder = URL(fileURLWithPath: "/tmp/recall-throwaway-copy")
    #expect {
        try TestHooksGate.check(folder, environment: [:])
    } throws: { error in
        "\(error)".hasPrefix("Refused: test hooks are off. Set RECALL_TEST_HOOKS=1")
    }
}

@Test func anUnknownTransitionIsRejectedBeforeAnythingIsSent() {
    #expect(throws: (any Error).self) { try SimulateCommand.parse(["hibernate"]) }
    #expect(throws: Never.self) { try SimulateCommand.parse(["display-sleep"]) }
}

@Test func statusShowsTheLastTransitionSubsystemsAndLoginItem() {
    let status = AppStatus(
        pid: 1,
        version: "test",
        accessibilityTrusted: true,
        state: .paused,
        writtenAt: Date(),
        lifecycle: LifecycleStatus(
            lastTransition: "lock",
            origin: "simulated",
            outcome: "handled",
            away: ["screen locked (simulated)"],
            subsystems: SubsystemStates(
                capture: "away (screen locked (simulated))",
                video: "away (screen locked (simulated))",
                audio: "away (screen locked (simulated))",
                indexer: "away (screen locked (simulated))"
            ),
            note: "call mode turned off because the screen locked",
            stillStopping: ["Visual record"],
            lockCheck: "confirmed on this macOS build (25A100)"
        ),
        loginItem: .enabled,
        appPath: "/Applications/Recall.app"
    )

    let lines = AppStatusLines.lifecycleLines(of: status)

    #expect(lines.contains("  Last transition: lock (simulated): handled"))
    #expect(
        lines.contains { $0.hasPrefix("  Subsystems: capture away (screen locked (simulated));") }
    )
    #expect(lines.contains("  Away: screen locked (simulated)"))
    #expect(lines.contains("  Lock check: confirmed on this macOS build (25A100)"))
    #expect(lines.contains("  Note: call mode turned off because the screen locked"))
    #expect(lines.contains("  Start at login: enabled, app at /Applications/Recall.app"))
    #expect(
        lines.contains("  Still stopping: Visual record (stop did not finish within 10 s)")
    )
}
