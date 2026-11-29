import Foundation
import RecallKit
import Testing

/// A login item that lives in memory, so tests never touch the Mac's real
/// login items. It counts calls and acts like macOS: registering moves to
/// `afterRegister`, unregistering moves to `.disabled`.
private final class FakeLoginItemService: LoginItemService, @unchecked Sendable {
    private let lock = NSLock()
    private var current: LoginItemStatus
    private let afterRegister: LoginItemStatus
    private let registerError: (any Error)?
    private(set) var registerCalls = 0
    private(set) var unregisterCalls = 0
    private(set) var settingsOpened = 0

    init(
        status: LoginItemStatus,
        afterRegister: LoginItemStatus = .enabled,
        registerError: (any Error)? = nil
    ) {
        self.current = status
        self.afterRegister = afterRegister
        self.registerError = registerError
    }

    func status() -> LoginItemStatus {
        lock.withLock { current }
    }

    func register() throws {
        try lock.withLock {
            registerCalls += 1
            if let registerError { throw registerError }
            current = afterRegister
        }
    }

    func unregister() throws {
        lock.withLock {
            unregisterCalls += 1
            current = .disabled
        }
    }

    func openSystemSettings() {
        lock.withLock { settingsOpened += 1 }
    }
}

private struct Refused: Error {}

@Test func enablingRegistersOnceAndDisablingUnregisters() throws {
    let fake = FakeLoginItemService(status: .disabled)
    let loginItem = LoginItem(service: fake)

    #expect(try loginItem.setEnabled(true) == .enabled)
    #expect(try loginItem.setEnabled(true) == .enabled)
    #expect(fake.registerCalls == 1)

    #expect(try loginItem.setEnabled(false) == .disabled)
    #expect(try loginItem.setEnabled(false) == .disabled)
    #expect(fake.unregisterCalls == 1)
    #expect(fake.settingsOpened == 0)
}

@Test func approvalNeededOpensLoginItemsSettings() throws {
    let fake = FakeLoginItemService(status: .disabled, afterRegister: .requiresApproval)
    let loginItem = LoginItem(service: fake)

    #expect(try loginItem.setEnabled(true) == .requiresApproval)
    #expect(fake.settingsOpened == 1)
    #expect(loginItem.isOn)

    // Turning it off while it waits for approval removes the request.
    #expect(try loginItem.setEnabled(false) == .disabled)
    #expect(fake.unregisterCalls == 1)
}

@Test func aRefusedRegistrationThrows() {
    let fake = FakeLoginItemService(status: .disabled, registerError: Refused())
    #expect(throws: Refused.self) { try LoginItem(service: fake).setEnabled(true) }
    #expect(fake.status() == .disabled)
}

@Test func everyStatusHasAPlainDescription() {
    let statuses: [LoginItemStatus] = [.enabled, .disabled, .requiresApproval, .notFound]
    let lines = statuses.map(LoginItem.describe)
    #expect(Set(lines).count == statuses.count)
    #expect(LoginItem.describe(.requiresApproval).contains("Login Items"))
}
