import Foundation

struct ContextRangeGesture {
    enum Mode: String {
        case singleTap
        case doubleTap
    }

    enum Input {
        case fnDown(TimeInterval)
        case fnUp(TimeInterval)
        case modifiedFn(pressed: Bool)
        case otherKeyDown(repeating: Bool)
        case otherKeyUp
        case interrupted
    }

    var mode: Mode {
        didSet { interrupt() }
    }
    private var down: TimeInterval?
    private var ignoreUntilRelease = false
    private var firstRelease: TimeInterval?

    init(mode: Mode = .doubleTap) {
        self.mode = mode
    }

    var pending: Bool { down != nil || firstRelease != nil }

    private mutating func interrupt() {
        if down != nil { ignoreUntilRelease = true }
        down = nil
        firstRelease = nil
    }

    mutating func reset() {
        down = nil
        ignoreUntilRelease = false
        firstRelease = nil
    }

    mutating func receive(_ input: Input) -> Bool {
        switch input {
        case .modifiedFn(let pressed):
            reset()
            ignoreUntilRelease = pressed
        case .interrupted, .otherKeyDown, .otherKeyUp:
            interrupt()
        case .fnDown(let time):
            guard down == nil, !ignoreUntilRelease else {
                ignoreUntilRelease = true
                return false
            }
            if let firstRelease, !(0.08...0.45).contains(time - firstRelease) {
                self.firstRelease = nil
            }
            down = time
        case .fnUp(let time):
            guard !ignoreUntilRelease, let down, (0.02...0.35).contains(time - down) else {
                reset()
                return false
            }
            self.down = nil
            if mode == .singleTap { return true }
            if let firstRelease, (0.1...0.8).contains(time - firstRelease) {
                reset()
                return true
            }
            firstRelease = time
        }
        return false
    }
}

enum ContextRangeMenu: Equatable {
    case off
    case ready
    case marking
}

struct ContextRangeState {
    struct MarkedRange {
        let bounds: ClosedRange<Date>

        var command: String {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            let start = formatter.string(from: bounds.lowerBound)
            let end = formatter.string(from: bounds.upperBound)
            return "$recall-context from \(start) to \(end)"
        }
    }

    enum Phase: Equatable {
        case disabled
        case idle
        case marking(Date)
    }

    private(set) var phase = Phase.disabled
    private var gesture = ContextRangeGesture()

    var pending: Bool { gesture.pending }
    var markedSince: Date? {
        if case .marking(let start) = phase { return start }
        return nil
    }
    var mode: ContextRangeGesture.Mode {
        get { gesture.mode }
        set { gesture.mode = newValue }
    }

    mutating func setEnabled(_ enabled: Bool) {
        gesture.reset()
        phase = enabled ? .idle : .disabled
    }

    mutating func resume(from start: Date) {
        gesture.reset()
        if phase == .idle { phase = .marking(start) }
    }

    mutating func cancel() {
        gesture.reset()
        if phase != .disabled { phase = .idle }
    }

    mutating func receive(_ input: ContextRangeGesture.Input, at date: Date, available: Bool)
        -> MarkedRange?
    {
        guard phase != .disabled else { return nil }
        guard available else { cancel(); return nil }
        guard gesture.receive(input) else { return nil }
        return toggle(at: date, available: available)
    }

    mutating func toggle(at date: Date, available: Bool) -> MarkedRange? {
        gesture.reset()
        guard phase != .disabled else { return nil }
        guard available else { cancel(); return nil }
        switch phase {
        case .disabled: return nil
        case .idle: phase = .marking(date)
        case .marking(let start):
            phase = .idle
            guard date > start else { return nil }
            return MarkedRange(bounds: start...date)
        }
        return nil
    }
}
