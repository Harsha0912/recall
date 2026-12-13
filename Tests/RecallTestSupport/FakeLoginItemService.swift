import Foundation
import RecallKit

public final class FakeLoginItemService: LoginItemService, @unchecked Sendable {
    private let lock = NSLock()
    private var current: LoginItemStatus
    private let afterRegister: LoginItemStatus
    private let registerError: (any Error)?
    public private(set) var registerCalls = 0
    public private(set) var unregisterCalls = 0
    public private(set) var settingsOpened = 0

    public init(
        status: LoginItemStatus = .disabled,
        afterRegister: LoginItemStatus = .enabled,
        registerError: (any Error)? = nil
    ) {
        self.current = status
        self.afterRegister = afterRegister
        self.registerError = registerError
    }

    public func status() -> LoginItemStatus {
        lock.withLock { current }
    }

    public func register() throws {
        try lock.withLock {
            registerCalls += 1
            if let registerError { throw registerError }
            current = afterRegister
        }
    }

    public func unregister() throws {
        lock.withLock {
            unregisterCalls += 1
            current = .disabled
        }
    }

    public func openSystemSettings() {
        lock.withLock { settingsOpened += 1 }
    }
}
