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

    func status(_ app: AIApp) -> AIAppState {
        checks.append(app)
        return state
    }

    func connect(_ app: AIApp) throws -> AIAppState {
        changes.append(.connect(app))
        if let failure { throw failure }
        return .registered
    }

    func disconnect(_ app: AIApp) throws -> AIAppState {
        changes.append(.disconnect(app))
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
