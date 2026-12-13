import RecallKit
import Testing

@testable import RecallApp

private actor TestAIApps: AIAppManaging {
    enum Failure: Error { case privateDetails }
    private(set) var changes: [AIAppChange] = []
    var state: AIAppState = .available
    var fail = false

    func setStatus(_ state: AIAppState, fail: Bool = false) {
        self.state = state
        self.fail = fail
    }

    private(set) var checks: [AIApp] = []

    func detect(_ app: AIApp) -> AIAppState { .detected }

    func status(_ app: AIApp) -> AIAppState {
        checks.append(app)
        return state
    }

    func connect(_ app: AIApp) throws -> AIAppState {
        changes.append(.connect(app))
        if fail { throw Failure.privateDetails }
        return .registered
    }

    func disconnect(_ app: AIApp) -> AIAppState {
        changes.append(.disconnect(app))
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
    #expect(model.states[.codex]?.label == "Connected")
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
    await setup.setStatus(.available, fail: true)
    await model.check(.claudeDesktop)
    model.request(.claudeDesktop)
    await model.confirm()
    #expect(model.states[.claudeDesktop] == .unavailable)
    #expect(model.change(for: .claudeDesktop) == nil)
    await model.check(.claudeDesktop)
    #expect(model.change(for: .claudeDesktop) == .connect(.claudeDesktop))
    #expect(await setup.changes == [.connect(.claudeDesktop)])
}
