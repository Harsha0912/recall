import RecallKit
import Testing

@testable import RecallApp

private actor TestAIApps: AIAppManaging {
    enum Failure: Error { case privateDetails }
    private(set) var changes: [AIAppChange] = []
    var state: AIAppState = .available
    var failure: (any Error)?

    func setStatus(_ state: AIAppState, failure: (any Error)? = nil) {
        self.state = state
        self.failure = failure
    }

    private(set) var checks: [AIApp] = []

    func detect(_ app: AIApp) -> AIAppState { .detected }

    private(set) var hanging = false
    private var hangs = false
    private var finishesAnyway = false
    private var slowCheck = false

    func hang(finishesAnyway: Bool = false) {
        hangs = true
        self.finishesAnyway = finishesAnyway
    }

    func release() { hangs = false }

    func setSlowCheck(_ slow: Bool) { slowCheck = slow }

    private func answer() async throws {
        guard hangs else { return }
        hanging = true
        defer { hanging = false }
        do {
            while hangs { try await Task.sleep(for: .milliseconds(5)) }
        } catch {
            hangs = false
            if !finishesAnyway { throw error }
        }
    }

    func check(_ app: AIApp) async throws -> AIAppState {
        checks.append(app)
        try await answer()
        if slowCheck { throw AISetupError.slow }
        return state
    }

    func connect(_ app: AIApp) async throws -> AIAppState {
        changes.append(.connect(app))
        try await answer()
        if let failure { throw failure }
        return .registered
    }

    func disconnect(_ app: AIApp) async throws -> AIAppState {
        changes.append(.disconnect(app))
        try await answer()
        if let failure { throw failure }
        return .available
    }
}

@MainActor
@Test func connectWaitsForConfirmationAndVerification() async {
    let setup = TestAIApps()
    let model = AIAppsModel(setup: setup)
    await model.detect()
    #expect(model.states[.codex] == .detected)
    #expect(model.change(for: .codex) == nil)
    #expect(await setup.checks.isEmpty)
    await model.check(.claudeDesktop)
    #expect(await setup.checks == [.claudeDesktop])
    await model.check(.codex)
    model.request(.codex)
    #expect(model.pending == .connect(.codex))
    model.cancel()
    await model.confirm()
    #expect(await setup.changes.isEmpty)
    model.request(.codex)
    await model.confirm()
    #expect(model.states[.codex]?.label == "Configured")
    #expect(model.change(for: .codex) == .disconnect(.codex))
    #expect(model.change(for: .claudeDesktop) == .connect(.claudeDesktop))
    await setup.setStatus(.connected)
    await model.check(.codex)
    #expect(model.states[.codex]?.label == "Recent session")
    #expect(model.guidance(for: .codex)?.contains("session only") == true)
    model.request(.codex)
    model.cancel()
    await model.confirm()
    #expect(await setup.changes == [.connect(.codex)])
    model.request(.codex)
    await model.confirm()
    #expect(model.change(for: .codex) == .connect(.codex))
    #expect(await setup.changes == [.connect(.codex), .disconnect(.codex)])
    #expect(model.removed == [.codex])
    await setup.setStatus(.registered)
    await model.check(.codex)
    #expect(model.removed.isEmpty)
    #expect(model.states[.codex]?.label == "Configured")
}

@MainActor
@Test func unsafeOrAbsentClientsNeverOfferChanges() async {
    let setup = TestAIApps()
    let model = AIAppsModel(setup: setup)
    for state in [AIAppState.notInstalled, .conflict, .unmanaged, .unavailable] {
        await setup.setStatus(state)
        await model.check(.claudeDesktop)
        #expect(model.change(for: .claudeDesktop) == nil)
        model.request(.claudeDesktop)
        await model.confirm()
    }
    #expect(await setup.changes.isEmpty)
}

@MainActor
@Test func retryAfterAnErrorOnlyChecksStatus() async {
    let setup = TestAIApps()
    let model = AIAppsModel(setup: setup)
    await setup.setStatus(.available, failure: TestAIApps.Failure.privateDetails)
    await model.check(.claudeDesktop)
    model.request(.claudeDesktop)
    await model.confirm()
    #expect(model.states[.claudeDesktop] == .unavailable)
    #expect(model.change(for: .claudeDesktop) == nil)
    #expect(model.guidance(for: .claudeDesktop) == "Connect failed. Check the app’s settings.")
    await model.check(.claudeDesktop)
    #expect(model.change(for: .claudeDesktop) == .connect(.claudeDesktop))
    #expect(await setup.changes == [.connect(.claudeDesktop)])
}

@MainActor
@Test func setupFailuresShowOnlyTheAffectedActionAndSafeReason() async {
    let setup = TestAIApps()
    let model = AIAppsModel(setup: setup)
    await setup.setStatus(.available, failure: AISetupError.changed)
    await model.check(.claudeDesktop)
    model.request(.claudeDesktop)
    await model.confirm()
    await setup.setStatus(.registered, failure: AISetupError.unsafe)
    await model.check(.codex)
    model.request(.codex)
    await model.confirm()

    #expect(
        model.guidance(for: .claudeDesktop)?.hasPrefix("Connect failed. The configuration changed.")
            == true
    )
    #expect(
        model.guidance(for: .codex)?.hasPrefix("Disconnect failed. Recall could not safely") == true
    )
    await setup.setStatus(.unavailable)
    await model.check(.codex)
    #expect(model.guidance(for: .codex)?.hasPrefix("Disconnect failed.") == true)
    await setup.setStatus(.available)
    await model.check(.claudeDesktop)
    #expect(model.guidance(for: .claudeDesktop) == AIApp.claudeDesktop.guidance(for: .available))
    #expect(model.guidance(for: .codex)?.hasPrefix("Disconnect failed.") == true)
    #expect(await setup.changes == [.connect(.claudeDesktop), .disconnect(.codex)])
    await model.detect()
    #expect(model.guidance(for: .codex) == AIApp.codex.guidance(for: .detected))
}

@MainActor
@Test func aSlowCheckSaysSoUntilTheNextAnswer() async {
    let setup = TestAIApps()
    let model = AIAppsModel(setup: setup)
    await setup.setSlowCheck(true)
    await model.check(.codex)
    #expect(model.states[.codex] == .unavailable)
    #expect(model.guidance(for: .codex) == "Codex took too long to answer. Try again.")
    #expect(model.change(for: .codex) == nil)
    #expect(!model.busy)
    await setup.setSlowCheck(false)
    await setup.setStatus(.unavailable)
    await model.check(.codex)
    #expect(model.guidance(for: .codex) == AIApp.codex.guidance(for: .unavailable))
}

@MainActor
@Test func aSlowCheckDoesNotEraseAFailedDisconnect() async {
    let setup = TestAIApps()
    let model = AIAppsModel(setup: setup)
    await setup.setStatus(.registered, failure: AISetupError.unsafe)
    await model.check(.codex)
    model.request(.codex)
    await model.confirm()
    await setup.setSlowCheck(true)
    await model.check(.codex)
    #expect(model.guidance(for: .codex)?.hasPrefix("Codex took too long to answer.") == true)
    #expect(model.guidance(for: .codex)?.hasSuffix("Codex may still have access.") == true)
    await setup.setSlowCheck(false)
    await setup.setStatus(.unavailable)
    await model.check(.codex)
    #expect(model.guidance(for: .codex)?.hasPrefix("Disconnect failed.") == true)
}

@MainActor
@Test(.timeLimit(.minutes(5)), arguments: [true, false])
func aConnectThatCouldNotBeUndoneIsStillShownAfterReopening(failed: Bool) async throws {
    let setup = TestAIApps()
    let model = AIAppsModel(setup: setup)
    await setup.setStatus(.available, failure: failed ? AISetupError.changed : nil)
    await model.check(.codex)
    model.request(.codex)
    await setup.hang(finishesAnyway: true)
    let task = Task { await model.confirm() }
    while await !setup.hanging { try await Task.sleep(for: .milliseconds(5)) }
    model.cancel()
    await task.value
    await model.detect()
    #expect(model.states[.claudeDesktop] == .detected)
    #expect(model.states[.codex] == (failed ? .unavailable : .registered))
    if failed {
        #expect(
            model.guidance(for: .codex)?.hasPrefix("Connect failed. The configuration changed.")
                == true
        )
    }
    await setup.setStatus(.unavailable)
    await model.check(.codex)
    await model.detect()
    #expect(model.states[.codex] == .unavailable)
    await setup.setStatus(.available)
    await model.check(.codex)
    await model.detect()
    #expect(model.states[.codex] == .detected)
}

@MainActor
@Test func aDisconnectThatRanOutOfTimeNeverSaysAccessIsGone() async {
    let setup = TestAIApps()
    let model = AIAppsModel(setup: setup)
    await setup.setStatus(.registered, failure: AISetupError.undone)
    await model.check(.codex)
    model.request(.codex)
    await model.confirm()
    #expect(model.removed.isEmpty)
    #expect(
        model.guidance(for: .codex)
            == "Disconnect failed. Codex took too long to answer. Recall put its settings back. Try again. Codex may still have access."
    )
}

private enum Waiting: CaseIterable { case check, connect, disconnect }

@MainActor
@Test(.timeLimit(.minutes(5)), arguments: Waiting.allCases)
private func cancelEndsTheWaitAndKeepsWhatWasKnown(_ waiting: Waiting) async throws {
    let setup = TestAIApps()
    let model = AIAppsModel(setup: setup)
    let known: AIAppState = waiting == .disconnect ? .registered : .available
    await setup.setStatus(known)
    await model.check(.codex)
    await setup.hang()
    if waiting != .check { model.request(.codex) }
    let task = Task {
        if waiting == .check { await model.check(.codex) } else { await model.confirm() }
    }
    while await !setup.hanging { try await Task.sleep(for: .milliseconds(5)) }
    #expect(model.busy)
    #expect(model.canCancel)
    model.cancel()
    await task.value
    #expect(!model.busy)
    #expect(!model.canCancel)
    #expect(model.states[.codex] == known)
    let stopped: String? =
        switch waiting {
        case .check: nil
        case .connect: "Connect was stopped. \(AIApp.codex.stopAccess)"
        case .disconnect: "Disconnect was stopped. Codex may still have access."
        }
    #expect(model.failures[.codex] == stopped)
    #expect(model.removed.isEmpty)
    guard waiting != .check else { return }
    await model.detect()
    #expect(model.states[.codex] == known)
    #expect(model.guidance(for: .codex) == stopped)
}

@MainActor
@Test(.timeLimit(.minutes(5)), arguments: [true, false])
func aConfirmedDisconnectGoesOnWhenTheWindowCloses(works: Bool) async throws {
    let setup = TestAIApps()
    let model = AIAppsModel(setup: setup)
    await setup.setStatus(.registered, failure: works ? nil : AISetupError.undone)
    await model.check(.codex)
    model.request(.codex)
    await setup.hang()
    let task = Task { await model.confirm() }
    while await !setup.hanging { try await Task.sleep(for: .milliseconds(5)) }
    model.windowClosed()
    await setup.release()
    await task.value
    await model.detect()
    #expect(model.states[.claudeDesktop] == .detected)
    #expect(model.states[.codex] == (works ? .detected : .unavailable))
    if !works {
        #expect(model.guidance(for: .codex)?.hasPrefix("Disconnect failed.") == true)
    }
}

@MainActor
@Test(.timeLimit(.minutes(5)), arguments: [true, false])
func aClickCountsWhenTheWindowClosesRightAfterIt(connects: Bool) async throws {
    let setup = TestAIApps()
    let model = AIAppsModel(setup: setup)
    await setup.setStatus(connects ? .available : .registered)
    await model.check(.codex)
    model.request(.codex)
    let change = try #require(model.takeConfirmed())
    model.windowClosed()
    if connects { await setup.hang() }
    await model.carryOut(change)
    #expect(await setup.changes == [change])
    #expect(model.states[.codex] == .available)
    #expect(!model.busy)
    if connects {
        #expect(model.guidance(for: .codex)?.hasPrefix("Connect was stopped.") == true)
    } else {
        #expect(model.removed == [.codex])
    }
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func closingTheWindowStopsAConnectAndSaysSo() async throws {
    let setup = TestAIApps()
    let model = AIAppsModel(setup: setup)
    await setup.setStatus(.available)
    await model.check(.codex)
    model.request(.codex)
    await setup.hang()
    let task = Task { await model.confirm() }
    while await !setup.hanging { try await Task.sleep(for: .milliseconds(5)) }
    model.windowClosed()
    await task.value
    await model.detect()
    #expect(model.states[.codex] == .available)
    #expect(model.guidance(for: .codex)?.hasPrefix("Connect was stopped.") == true)
}

@MainActor
@Test func aFailedConnectSaysWhenAccessMayRemain() async {
    for (failure, end) in [
        (AISetupError.changed, "Codex may still have access."),
        (.undone, AIApp.codex.stopAccess),
        (.slow, "Try again."),
    ] {
        let setup = TestAIApps()
        let model = AIAppsModel(setup: setup)
        await setup.setStatus(.available, failure: failure)
        await model.check(.codex)
        model.request(.codex)
        await model.confirm()
        #expect(model.guidance(for: .codex)?.hasSuffix(end) == true)
    }
}
