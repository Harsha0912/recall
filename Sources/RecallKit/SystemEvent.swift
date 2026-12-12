import Foundation

public enum SystemEvent: String, Codable, CaseIterable, Sendable {
    case sleep
    case wake
    case lock
    case unlock
    case displaySleep = "display-sleep"
    case displayWake = "display-wake"
    case screensaverStart = "screensaver-start"
    case screensaverStop = "screensaver-stop"
    case sessionResign = "session-resign"
    case sessionActive = "session-active"
    case powerAdapter = "power-adapter"
    case powerBattery = "power-battery"

    public static let simulatable: [SystemEvent] = [
        .sleep, .wake, .lock, .unlock, .displaySleep, .displayWake,
    ]
}

public enum TransitionOrigin: String, Codable, Sendable {
    case system
    case simulated
}

public struct SessionProbe: Equatable, Sendable {
    public var screenLocked: Bool?
    public var onConsole: Bool?
    public var displayAsleep: Bool?

    public init(screenLocked: Bool? = nil, onConsole: Bool? = nil, displayAsleep: Bool? = nil) {
        self.screenLocked = screenLocked
        self.onConsole = onConsole
        self.displayAsleep = displayAsleep
    }

    public static let unknown = SessionProbe()
    public static let unlocked = SessionProbe(
        screenLocked: false,
        onConsole: true,
        displayAsleep: false
    )

    public var showsLocked: Bool { screenLocked == true }
    public var showsOtherUser: Bool { onConsole == false }
    public var showsUnlocked: Bool { screenLocked == false && onConsole == true }
    public var showsDisplayAwake: Bool { displayAsleep == false }
}

public final class SleepAcknowledgement: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private let acknowledge: @Sendable () -> Void

    public init(_ acknowledge: @escaping @Sendable () -> Void) {
        self.acknowledge = acknowledge
    }

    public var isDone: Bool { lock.withLock { done } }

    public func callAsFunction() {
        let first = lock.withLock {
            defer { done = true }
            return !done
        }
        if first {
            acknowledge()
        }
    }
}

@MainActor
public protocol SystemStateSource: AnyObject {
    func start(deliver: @escaping @MainActor (SystemEvent, SleepAcknowledgement?) -> Void)
    func stop()
    func probe() -> SessionProbe
}
