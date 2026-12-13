import Foundation
import RecallKit
import RecallTestSupport
import Testing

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
