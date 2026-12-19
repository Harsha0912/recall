import Foundation

struct ContextRangeGesture {
    enum Input {
        case fnDown(TimeInterval)
        case fnUp(TimeInterval)
        case interrupted
    }

    private var down: TimeInterval?
    private var firstRelease: TimeInterval?

    var pending: Bool { down != nil || firstRelease != nil }

    mutating func reset() {
        down = nil
        firstRelease = nil
    }

    mutating func receive(_ input: Input) -> Bool {
        switch input {
        case .interrupted:
            reset()
        case .fnDown(let time):
            guard down == nil else { reset(); return false }
            if let firstRelease, !(0.08...0.45).contains(time - firstRelease) {
                self.firstRelease = nil
            }
            down = time
        case .fnUp(let time):
            guard let down, (0.02...0.35).contains(time - down) else {
                reset()
                return false
            }
            self.down = nil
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

    mutating func setEnabled(_ enabled: Bool) {
        gesture.reset()
        phase = enabled ? .idle : .disabled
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
