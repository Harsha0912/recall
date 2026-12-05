import CoreGraphics

public struct WindowDoubt: Hashable, Sendable {
    public var isOnScreen: Bool
    public var minimized: Bool?
    public var layer: Int
    public var isSmall: Bool
    public var listed: Bool
    public var walked: Bool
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
        foundAddressField = facts.walk?.foundAddressField ?? false
        readAddressField = facts.walk?.readAddressField ?? false
        hitLimit = facts.walk?.hitLimit ?? false
        sharesFrame = facts.sharesFrame
        outOfTime = facts.outOfTime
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

    public var line: String {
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
        return "\(app): \(windows.count) \(noun) in doubt (\(described.joined(separator: "; ")))"
    }
}
