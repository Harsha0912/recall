import CoreGraphics

public struct WindowDoubt: Hashable, Sendable {
    public var isOnScreen: Bool
    public var minimized: Bool?
    public var layer: Int
    public var isSmall: Bool
    public var listed: Bool
    public var walked: Bool
    private let mismatch: WindowMismatch?
    public var foundAddressField: Bool
    public var readAddressField: Bool
    public var hitLimit: Bool
    public var sharesFrame: Bool
    public var outOfTime: Bool

    init(window: ScreenWindow, facts: WindowReadFacts?) {
        let facts = facts ?? WindowReadFacts()
        isOnScreen = window.isOnScreen
        minimized = facts.minimized
        layer = window.layer
        isSmall =
            window.frame.width < ScreenWindow.normalMinimumSide
            || window.frame.height < ScreenWindow.normalMinimumSide
        listed = facts.listed
        walked = facts.walk != nil
        mismatch = facts.mismatch
        foundAddressField = facts.walk?.foundAddressField ?? false
        readAddressField = facts.walk?.readAddressField ?? false
        hitLimit = facts.walk?.hitLimit ?? false
        sharesFrame = facts.sharesFrame
        outOfTime = facts.outOfTime
    }

    public var isProbablyOnAnotherSpace: Bool {
        !isOnScreen && minimized != true && layer == 0 && !isSmall && !listed && !outOfTime
    }

    public var facts: [String] {
        var parts = [isOnScreen ? "on screen" : "not on screen"]
        switch minimized {
        case true?: parts.append("minimized")
        case false?: parts.append("not minimized")
        case nil: parts.append("minimized unknown")
        }
        parts.append("layer \(layer)")
        parts.append(isSmall ? "small" : "normal size")
        if outOfTime {
            parts.append("the survey ran out of time before it")
        } else if !listed {
            parts.append("Accessibility did not list it")
        } else if !walked {
            parts.append("Accessibility listed it but no single match was walked")
            parts.append((mismatch ?? .ambiguous).rawValue)
        } else {
            parts.append(foundAddressField ? "address field found" : "no address field found")
            if foundAddressField {
                parts.append(
                    readAddressField ? "its value was read" : "its value could not be read"
                )
            }
            if hitLimit {
                parts.append("the walk hit its node or time limit")
            }
        }
        if sharesFrame {
            parts.append("same frame as another window")
        }
        return parts
    }
}

public struct AppWindowDoubts: Hashable, Sendable {
    public var app: String
    public var windows: [WindowDoubt]

    public func line(silencesEverything: Bool) -> String {
        var kinds: [[String]] = []
        var counts: [[String]: Int] = [:]
        for window in windows {
            let facts = window.facts
            if counts[facts] == nil {
                kinds.append(facts)
            }
            counts[facts, default: 0] += 1
        }
        let described = kinds.map { facts in
            let count = counts[facts] ?? 1
            let text = facts.joined(separator: ", ")
            return count > 1 ? "\(count) like this: \(text)" : text
        }
        let noun = windows.count == 1 ? "window" : "windows"
        let line =
            "\(app): \(windows.count) \(noun) in doubt (\(described.joined(separator: "; ")))"
        let elsewhere = windows.filter(\.isProbablyOnAnotherSpace).count
        guard elsewhere > 0 else { return line }
        let which =
            elsewhere == windows.count
            ? (elsewhere == 1 ? "It is" : "They are")
            : "\(elsewhere) \(elsewhere == 1 ? "is" : "are")"
        let effect =
            silencesEverything
            ? "all system audio is silenced, even while \(app) is quiet"
            : "system audio is silenced whenever \(app) plays sound"
        return line
            + ". \(which) probably on another Space, where Recall cannot read a window, so \(effect)"
    }
}

extension ScreenWindow {
    static let tinySide: CGFloat = 50

    static let stripTallest: CGFloat = 200

    static let stripRatio: CGFloat = 4

    func mayHoldAPage(among windows: [ScreenWindow]) -> Bool {
        guard !frame.isEmpty else { return true }
        if frame.width < Self.tinySide || frame.height < Self.tinySide {
            return false
        }
        return !isCompanionStrip(among: windows)
    }

    func isCompanionStrip(among windows: [ScreenWindow]) -> Bool {
        guard frame.height <= Self.stripTallest else { return false }
        return windows.contains { other in
            other.windowID != windowID && other.processID == processID
                && abs(other.frame.minX - frame.minX) <= 2
                && abs(other.frame.minY - frame.minY) <= 2
                && abs(other.frame.width - frame.width) <= 2
                && other.frame.height >= frame.height * Self.stripRatio
        }
    }
}
